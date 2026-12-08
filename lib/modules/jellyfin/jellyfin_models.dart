import 'dart:convert';

const int jellyfinTicksPerSecond = 10000000;
const int jellyfinTicksPerMillisecond = 10000;

Duration jellyfinTicksToDuration(int ticks) {
  if (ticks <= 0) {
    return Duration.zero;
  }
  return Duration(microseconds: ticks ~/ 10);
}

int durationToJellyfinTicks(Duration duration) {
  if (duration.isNegative) {
    return 0;
  }
  return duration.inMicroseconds * 10;
}

class JellyfinConfig {
  const JellyfinConfig({
    this.serverUrl = '',
    this.serverUrls = const <String>[],
    this.derivedServerUrls = const <String>[],
    this.resolvedCandidateServerUrls = const <String>[],
    this.activeServerUrl = '',
    this.username = '',
    this.password = '',
    this.accessToken = '',
    this.userId = '',
    this.serverName = '',
    this.serverVersion = '',
    this.serverId = '',
    this.deviceId = '',
  });

  final String serverUrl;
  final List<String> serverUrls;

  /// 由统一共享服务主机派生的额外候选地址（不落盘到 Jellyfin 自身配置）。
  final List<String> derivedServerUrls;

  /// 由 `JellyfinService` 预合并并按优先级排序的完整候选地址列表（可选）。
  final List<String> resolvedCandidateServerUrls;

  final String activeServerUrl;
  final String username;
  final String password;
  final String accessToken;
  final String userId;
  final String serverName;
  final String serverVersion;
  /// 已绑定的 Jellyfin 服务器实例标识（ServerId）。
  final String serverId;
  final String deviceId;

  List<String> get candidateServerUrls {
    final cleaned = <String>[];
    for (final raw in serverUrls) {
      final trimmed = raw.trim();
      if (trimmed.isNotEmpty) {
        cleaned.add(trimmed);
      }
    }
    if (cleaned.isNotEmpty) {
      return List<String>.unmodifiable(cleaned);
    }
    final legacy = serverUrl.trim();
    if (legacy.isNotEmpty) {
      return List<String>.unmodifiable(<String>[legacy]);
    }
    return const <String>[];
  }

  /// 返回实际用于探测与故障切换的完整候选地址（含共享服务主机派生候选，已去重）。
  ///
  /// 若未配置共享主机或无派生地址，则原样返回 [candidateServerUrls]。
  List<String> get allCandidateServerUrls {
    if (resolvedCandidateServerUrls.isNotEmpty) {
      final cleaned = <String>[];
      final seen = <String>{};
      for (final raw in resolvedCandidateServerUrls) {
        final trimmed = raw.trim();
        if (trimmed.isEmpty) {
          continue;
        }
        if (seen.add(_stripTrailingSlashes(trimmed))) {
          cleaned.add(trimmed);
        }
      }
      if (cleaned.isNotEmpty) {
        return List<String>.unmodifiable(cleaned);
      }
    }

    final custom = candidateServerUrls;
    if (derivedServerUrls.isEmpty) {
      return custom;
    }

    final merged = <String>[];
    final seen = <String>{};
    for (final raw in custom) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) {
        continue;
      }
      if (seen.add(_stripTrailingSlashes(trimmed))) {
        merged.add(trimmed);
      }
    }
    for (final raw in derivedServerUrls) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) {
        continue;
      }
      if (seen.add(_stripTrailingSlashes(trimmed))) {
        merged.add(trimmed);
      }
    }
    return List<String>.unmodifiable(merged);
  }

  String get primaryServerUrl {
    final candidates = candidateServerUrls;
    if (candidates.isNotEmpty) {
      return candidates.first;
    }
    final all = allCandidateServerUrls;
    return all.isNotEmpty ? all.first : '';
  }

  String get effectiveServerUrl {
    final active = activeServerUrl.trim();
    final candidates = allCandidateServerUrls;
    if (active.isNotEmpty) {
      final normalizedActive = _stripTrailingSlashes(active);
      if (candidates.isEmpty ||
          candidates.any(
            (candidate) => _stripTrailingSlashes(candidate) == normalizedActive,
          )) {
        return active;
      }
    }
    // 未确立活跃地址前优先使用用户手填的主地址，不将未经身份校验的派生地址直接作为默认地址。
    final primary = primaryServerUrl;
    if (primary.isNotEmpty) {
      return primary;
    }
    return candidates.isNotEmpty ? candidates.first : '';
  }

  bool get isConfigured =>
      candidateServerUrls.isNotEmpty && username.trim().isNotEmpty;

  bool get hasSession =>
      isConfigured &&
      accessToken.trim().isNotEmpty &&
      userId.trim().isNotEmpty;

  String get normalizedBaseUrl => _stripTrailingSlashes(effectiveServerUrl);

  String get normalizedPrimaryUrl => _stripTrailingSlashes(primaryServerUrl);

  JellyfinConfig copyWith({
    String? serverUrl,
    List<String>? serverUrls,
    List<String>? derivedServerUrls,
    List<String>? resolvedCandidateServerUrls,
    String? activeServerUrl,
    String? username,
    String? password,
    String? accessToken,
    String? userId,
    String? serverName,
    String? serverVersion,
    String? serverId,
    String? deviceId,
  }) {
    final shouldResetResolved =
        resolvedCandidateServerUrls == null &&
        (serverUrl != null || serverUrls != null || derivedServerUrls != null);
    return JellyfinConfig(
      serverUrl: serverUrl ?? this.serverUrl,
      serverUrls: serverUrls ?? this.serverUrls,
      derivedServerUrls: derivedServerUrls ?? this.derivedServerUrls,
      resolvedCandidateServerUrls: resolvedCandidateServerUrls ??
          (shouldResetResolved
              ? const <String>[]
              : this.resolvedCandidateServerUrls),
      activeServerUrl: activeServerUrl ?? this.activeServerUrl,
      username: username ?? this.username,
      password: password ?? this.password,
      accessToken: accessToken ?? this.accessToken,
      userId: userId ?? this.userId,
      serverName: serverName ?? this.serverName,
      serverVersion: serverVersion ?? this.serverVersion,
      serverId: serverId ?? this.serverId,
      deviceId: deviceId ?? this.deviceId,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is JellyfinConfig &&
        other.serverUrl == serverUrl &&
        _stringListEquals(other.serverUrls, serverUrls) &&
        _stringListEquals(other.derivedServerUrls, derivedServerUrls) &&
        _stringListEquals(
          other.resolvedCandidateServerUrls,
          resolvedCandidateServerUrls,
        ) &&
        other.activeServerUrl == activeServerUrl &&
        other.username == username &&
        other.password == password &&
        other.accessToken == accessToken &&
        other.userId == userId &&
        other.serverName == serverName &&
        other.serverVersion == serverVersion &&
        other.serverId == serverId &&
        other.deviceId == deviceId;
  }

  @override
  int get hashCode => Object.hash(
        serverUrl,
        Object.hashAll(serverUrls),
        Object.hashAll(derivedServerUrls),
        Object.hashAll(resolvedCandidateServerUrls),
        activeServerUrl,
        username,
        password,
        accessToken,
        userId,
        serverName,
        serverVersion,
        serverId,
        deviceId,
      );

  @override
  String toString() {
    return 'JellyfinConfig(serverUrl: $serverUrl, '
        'serverUrls: ${serverUrls.length}, '
        'derivedServerUrls: ${derivedServerUrls.length}, '
        'activeServerUrl: $activeServerUrl, '
        'username: $username, userId: $userId, serverName: $serverName, '
        'serverVersion: $serverVersion, serverId: $serverId, deviceId: $deviceId, '
        'hasPassword: ${password.isNotEmpty}, '
        'hasAccessToken: ${accessToken.isNotEmpty})';
  }
}

class JellyfinConnectionResult {
  const JellyfinConnectionResult({
    required this.serverName,
    required this.serverVersion,
    required this.serverId,
    required this.userName,
    required this.userId,
    required this.accessToken,
    this.activeServerUrl = '',
  });

  final String serverName;
  final String serverVersion;
  final String serverId;
  final String userName;
  final String userId;
  final String accessToken;
  final String activeServerUrl;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is JellyfinConnectionResult &&
        other.serverName == serverName &&
        other.serverVersion == serverVersion &&
        other.serverId == serverId &&
        other.userName == userName &&
        other.userId == userId &&
        other.accessToken == accessToken &&
        other.activeServerUrl == activeServerUrl;
  }

  @override
  int get hashCode => Object.hash(
        serverName,
        serverVersion,
        serverId,
        userName,
        userId,
        accessToken,
        activeServerUrl,
      );

  @override
  String toString() {
    return 'JellyfinConnectionResult(serverName: $serverName, '
        'serverVersion: $serverVersion, serverId: $serverId, '
        'userName: $userName, userId: $userId, '
        'activeServerUrl: $activeServerUrl, '
        'hasAccessToken: ${accessToken.isNotEmpty})';
  }
}

class JellyfinLibraryView {
  const JellyfinLibraryView({
    required this.id,
    required this.name,
    this.collectionType = '',
    this.type = '',
  });

  final String id;
  final String name;
  final String collectionType;
  final String type;

  factory JellyfinLibraryView.fromJson(Map<String, dynamic> json) {
    return JellyfinLibraryView(
      id: _asString(json['Id'] ?? json['id']),
      name: _asString(json['Name'] ?? json['name']),
      collectionType:
          _asString(json['CollectionType'] ?? json['collectionType']),
      type: _asString(json['Type'] ?? json['type']),
    );
  }

  /// 序列化视图元数据用于本地缓存落盘。
  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'name': name,
      if (collectionType.isNotEmpty) 'collectionType': collectionType,
      if (type.isNotEmpty) 'type': type,
    };
  }

  String get displayTypeLabel {
    switch (collectionType.trim().toLowerCase()) {
      case 'tvshows':
        return '剧集';
      case 'movies':
        return '电影';
      case 'boxsets':
        return '合集';
      case 'mixed':
        return '混合媒体库';
      default:
        return '媒体库';
    }
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is JellyfinLibraryView &&
        other.id == id &&
        other.name == name &&
        other.collectionType == collectionType &&
        other.type == type;
  }

  @override
  int get hashCode => Object.hash(id, name, collectionType, type);
}

class JellyfinMediaStream {
  const JellyfinMediaStream({
    required this.index,
    required this.type,
    this.codec = '',
    this.language = '',
    this.displayTitle = '',
    this.rawTitle = '',
    this.channels = '',
    this.isExternal = false,
    this.isDefault = false,
    this.isForced = false,
    this.deliveryUrl,
    this.deliveryMethod,
    this.path,
  });

  static const Set<String> _textSubtitleCodecs = <String>{
    'ass',
    'ssa',
    'srt',
    'subrip',
    'vtt',
    'webvtt',
    'smi',
    'lrc',
    'txt',
  };

  final int index;
  final String type;
  final String codec;
  final String language;
  final String displayTitle;
  final String rawTitle;
  final String channels;
  final bool isExternal;
  final bool isDefault;
  final bool isForced;
  final String? deliveryUrl;
  final String? deliveryMethod;
  final String? path;

  factory JellyfinMediaStream.fromJson(Map<String, dynamic> json) {
    final rawDisplayTitle = _asString(
      json['DisplayTitle'] ?? json['displayTitle'],
    );
    final fallbackTitle = _asString(json['Title'] ?? json['title']);
    final channelLayout = _asString(
      json['ChannelLayout'] ?? json['channelLayout'],
    ).trim();
    final channelCount = _asNullableInt(json['Channels'] ?? json['channels']);
    final resolvedChannels = channelLayout.isNotEmpty
        ? channelLayout
        : (channelCount != null && channelCount > 0 ? '${channelCount}ch' : '');

    return JellyfinMediaStream(
      index: _asInt(json['Index'] ?? json['index']),
      type: _asString(json['Type'] ?? json['type']),
      codec: _asString(json['Codec'] ?? json['codec']),
      language: _asString(json['Language'] ?? json['language']),
      displayTitle:
          rawDisplayTitle.isNotEmpty ? rawDisplayTitle : fallbackTitle,
      rawTitle: fallbackTitle,
      channels: resolvedChannels,
      isExternal: _asBool(json['IsExternal'] ?? json['isExternal']),
      isDefault: _asBool(json['IsDefault'] ?? json['isDefault']),
      isForced: _asBool(json['IsForced'] ?? json['isForced']),
      deliveryUrl:
          _asNullableString(json['DeliveryUrl'] ?? json['deliveryUrl']),
      deliveryMethod:
          _asNullableString(json['DeliveryMethod'] ?? json['deliveryMethod']),
      path: _asNullableString(json['Path'] ?? json['path']),
    );
  }

  bool get isAudio => type.toLowerCase() == 'audio';

  bool get isSubtitle => type.toLowerCase() == 'subtitle';

  bool get isTextSubtitle =>
      isSubtitle && _textSubtitleCodecs.contains(codec.trim().toLowerCase());

  String get normalizedSubtitleExt {
    final normalized = codec.trim().toLowerCase();
    if (normalized.isEmpty) {
      return 'srt';
    }
    switch (normalized) {
      case 'subrip':
        return 'srt';
      case 'webvtt':
        return 'vtt';
      default:
        return normalized;
    }
  }
}

class JellyfinMediaSource {
  const JellyfinMediaSource({
    required this.id,
    this.container = '',
    this.size,
    this.bitrate,
    this.path,
    this.supportsDirectPlay = false,
    this.supportsDirectStream = false,
    this.supportsTranscoding = false,
    this.transcodingUrl,
    this.mediaStreams = const <JellyfinMediaStream>[],
  });

  final String id;
  final String container;
  final int? size;
  final int? bitrate;
  final String? path;
  final bool supportsDirectPlay;
  final bool supportsDirectStream;
  final bool supportsTranscoding;
  final String? transcodingUrl;
  final List<JellyfinMediaStream> mediaStreams;

  factory JellyfinMediaSource.fromJson(Map<String, dynamic> json) {
    return JellyfinMediaSource(
      id: _asString(json['Id'] ?? json['id']),
      container: _asString(json['Container'] ?? json['container']),
      size: _asNullableInt(json['Size'] ?? json['size']),
      bitrate: _asNullableInt(json['Bitrate'] ?? json['bitrate']),
      path: _asNullableString(json['Path'] ?? json['path']),
      supportsDirectPlay:
          _asBool(json['SupportsDirectPlay'] ?? json['supportsDirectPlay']),
      supportsDirectStream: _asBool(
        json['SupportsDirectStream'] ?? json['supportsDirectStream'],
      ),
      supportsTranscoding:
          _asBool(json['SupportsTranscoding'] ?? json['supportsTranscoding']),
      transcodingUrl:
          _asNullableString(json['TranscodingUrl'] ?? json['transcodingUrl']),
      mediaStreams:
          _parseMediaStreams(json['MediaStreams'] ?? json['mediaStreams']),
    );
  }
}

class JellyfinMediaItem {
  const JellyfinMediaItem({
    required this.id,
    required this.name,
    required this.type,
    this.parentId,
    this.seriesId,
    this.seriesName,
    this.seasonName,
    this.seasonNumber,
    this.episodeNumber,
    this.productionYear,
    this.communityRating,
    this.overview = '',
    this.primaryImageTag,
    this.seriesPrimaryImageTag,
    this.backdropImageTag,
    this.runTimeTicks = 0,
    this.playbackPositionTicks = 0,
    this.played = false,
    this.unplayedItemCount = 0,
    this.lastPlayedDate,
    this.originalLanguage,
    this.mediaSources = const <JellyfinMediaSource>[],
    this.mediaStreams = const <JellyfinMediaStream>[],
  });

  static final RegExp _twoKPattern = RegExp(r'(^|[^A-Z0-9])2K([^A-Z0-9]|$)');

  final String id;
  final String name;
  final String type;
  final String? parentId;
  final String? seriesId;
  final String? seriesName;
  final String? seasonName;
  final int? seasonNumber;
  final int? episodeNumber;
  final int? productionYear;
  final double? communityRating;
  final String overview;
  final String? primaryImageTag;
  final String? seriesPrimaryImageTag;
  final String? backdropImageTag;
  final int runTimeTicks;
  final int playbackPositionTicks;
  final bool played;
  final int unplayedItemCount;
  final DateTime? lastPlayedDate;
  final String? originalLanguage;
  final List<JellyfinMediaSource> mediaSources;
  final List<JellyfinMediaStream> mediaStreams;

  factory JellyfinMediaItem.fromJson(Map<String, dynamic> json) {
    final imageTags = _asMap(json['ImageTags'] ?? json['imageTags']);
    final primaryImageTag = _asNullableString(
      imageTags?['Primary'] ?? json['primaryImageTag'],
    );

    String? backdropImageTag;
    final rawBackdrops =
        json['BackdropImageTags'] ?? json['backdropImageTags'];
    if (rawBackdrops is List) {
      for (final entry in rawBackdrops) {
        final tag = _asNullableString(entry);
        if (tag != null) {
          backdropImageTag = tag;
          break;
        }
      }
    }
    backdropImageTag ??= _asNullableString(json['backdropImageTag']);

    final userData = _asMap(json['UserData'] ?? json['userData']);

    return JellyfinMediaItem(
      id: _asString(json['Id'] ?? json['id']),
      name: _asString(json['Name'] ?? json['name']),
      type: _asString(json['Type'] ?? json['type']),
      parentId: _asNullableString(json['ParentId'] ?? json['parentId']),
      seriesId: _asNullableString(json['SeriesId'] ?? json['seriesId']),
      seriesName: _asNullableString(json['SeriesName'] ?? json['seriesName']),
      seasonName: _asNullableString(json['SeasonName'] ?? json['seasonName']),
      seasonNumber: _asNullableInt(
        json['ParentIndexNumber'] ?? json['seasonNumber'],
      ),
      episodeNumber: _asNullableInt(
        json['IndexNumber'] ?? json['episodeNumber'],
      ),
      productionYear: _asNullableInt(
        json['ProductionYear'] ?? json['productionYear'],
      ),
      communityRating: _asNullableDouble(
        json['CommunityRating'] ?? json['communityRating'],
      ),
      overview: _asString(json['Overview'] ?? json['overview']),
      primaryImageTag: primaryImageTag,
      seriesPrimaryImageTag: _asNullableString(
        json['SeriesPrimaryImageTag'] ?? json['seriesPrimaryImageTag'],
      ),
      backdropImageTag: backdropImageTag,
      runTimeTicks: _asNonNegativeInt(
        json['RunTimeTicks'] ?? json['runTimeTicks'],
      ),
      playbackPositionTicks: _asNonNegativeInt(
        userData?['PlaybackPositionTicks'] ?? json['playbackPositionTicks'],
      ),
      played: _asBool(userData?['Played'] ?? json['played']),
      unplayedItemCount: _asNonNegativeInt(
        userData?['UnplayedItemCount'] ?? json['unplayedItemCount'],
      ),
      lastPlayedDate: _asNullableDateTime(
        userData?['LastPlayedDate'] ??
            userData?['lastPlayedDate'] ??
            json['lastPlayedDate'],
      ),
      originalLanguage: _asNullableString(
        json['OriginalLanguage'] ?? json['originalLanguage'],
      ),
      mediaSources:
          _parseMediaSources(json['MediaSources'] ?? json['mediaSources']),
      mediaStreams:
          _parseMediaStreams(json['MediaStreams'] ?? json['mediaStreams']),
    );
  }

  bool get isSeries => type == 'Series';
  bool get isMovie => type == 'Movie';
  bool get isEpisode => type == 'Episode';

  bool get hasPrimaryImage =>
      primaryImageTag != null && primaryImageTag!.isNotEmpty;

  bool get hasSeriesPrimaryImage =>
      seriesPrimaryImageTag != null && seriesPrimaryImageTag!.isNotEmpty;

  bool get hasBackdropImage =>
      backdropImageTag != null && backdropImageTag!.isNotEmpty;

  Duration get duration => jellyfinTicksToDuration(runTimeTicks);
  Duration get resumePosition => jellyfinTicksToDuration(playbackPositionTicks);

  double get progressRatio {
    if (played && playbackPositionTicks <= 0) {
      return 1.0;
    }
    if (runTimeTicks <= 0 || playbackPositionTicks <= 0) {
      return 0.0;
    }
    return (playbackPositionTicks / runTimeTicks).clamp(0.0, 1.0);
  }

  String get episodeCode => _formatEpisodeCode(seasonNumber, episodeNumber);

  String get displayEpisodeTitle {
    final code = episodeCode;
    final trimmedName = name.trim();
    if (code.isEmpty) {
      return trimmedName;
    }
    if (trimmedName.isEmpty) {
      return code;
    }
    if (trimmedName.toLowerCase().contains(code.toLowerCase())) {
      return trimmedName;
    }
    return '$code $trimmedName';
  }

  bool get hasExternalSubtitle {
    if (mediaStreams.any((stream) => stream.isSubtitle && stream.isExternal)) {
      return true;
    }
    for (final source in mediaSources) {
      if (source.mediaStreams
          .any((stream) => stream.isSubtitle && stream.isExternal)) {
        return true;
      }
    }
    return false;
  }

  JellyfinMediaStream? get _primaryVideoStream {
    for (final stream in mediaStreams) {
      if (stream.type.toLowerCase() == 'video') {
        return stream;
      }
    }
    for (final source in mediaSources) {
      for (final stream in source.mediaStreams) {
        if (stream.type.toLowerCase() == 'video') {
          return stream;
        }
      }
    }
    return null;
  }

  String? get videoResolutionLabel {
    final video = _primaryVideoStream;
    if (video == null) {
      return null;
    }
    final titleUpper = video.displayTitle.toUpperCase();
    if (titleUpper.contains('8K') || titleUpper.contains('4320')) {
      return '8K';
    }
    if (titleUpper.contains('4K') || titleUpper.contains('2160')) {
      return '4K';
    }
    if (titleUpper.contains('1440') || _twoKPattern.hasMatch(titleUpper)) {
      return '2K';
    }
    if (titleUpper.contains('1080')) {
      return '1080P';
    }
    if (titleUpper.contains('720')) {
      return '720P';
    }
    if (titleUpper.contains('576')) {
      return '576P';
    }
    if (titleUpper.contains('480')) {
      return '480P';
    }
    final codecUpper = video.codec.trim().toUpperCase();
    if (codecUpper.isNotEmpty) {
      return codecUpper;
    }
    return null;
  }

  /// 序列化首屏海报墙展示与点击所需的紧凑字段，省略 overview/mediaSources/mediaStreams 控制落盘体积。
  Map<String, dynamic> toCacheJson() {
    return <String, dynamic>{
      'id': id,
      'name': name,
      'type': type,
      if (parentId != null && parentId!.isNotEmpty) 'parentId': parentId,
      if (seriesId != null && seriesId!.isNotEmpty) 'seriesId': seriesId,
      if (seriesName != null && seriesName!.isNotEmpty)
        'seriesName': seriesName,
      if (seasonName != null && seasonName!.isNotEmpty)
        'seasonName': seasonName,
      if (seasonNumber != null) 'seasonNumber': seasonNumber,
      if (episodeNumber != null) 'episodeNumber': episodeNumber,
      if (productionYear != null) 'productionYear': productionYear,
      if (communityRating != null) 'communityRating': communityRating,
      if (primaryImageTag != null && primaryImageTag!.isNotEmpty)
        'primaryImageTag': primaryImageTag,
      if (seriesPrimaryImageTag != null && seriesPrimaryImageTag!.isNotEmpty)
        'seriesPrimaryImageTag': seriesPrimaryImageTag,
      if (backdropImageTag != null && backdropImageTag!.isNotEmpty)
        'backdropImageTag': backdropImageTag,
      if (runTimeTicks > 0) 'runTimeTicks': runTimeTicks,
      if (playbackPositionTicks > 0)
        'playbackPositionTicks': playbackPositionTicks,
      if (played) 'played': true,
      if (unplayedItemCount > 0) 'unplayedItemCount': unplayedItemCount,
      if (lastPlayedDate != null)
        'lastPlayedDate': lastPlayedDate!.toUtc().toIso8601String(),
      if (originalLanguage != null && originalLanguage!.isNotEmpty)
        'originalLanguage': originalLanguage,
    };
  }

  JellyfinMediaItem copyWith({
    int? playbackPositionTicks,
    bool? played,
    int? unplayedItemCount,
    DateTime? lastPlayedDate,
    bool clearLastPlayedDate = false,
  }) {
    return JellyfinMediaItem(
      id: id,
      name: name,
      type: type,
      parentId: parentId,
      seriesId: seriesId,
      seriesName: seriesName,
      seasonName: seasonName,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
      productionYear: productionYear,
      communityRating: communityRating,
      overview: overview,
      primaryImageTag: primaryImageTag,
      seriesPrimaryImageTag: seriesPrimaryImageTag,
      backdropImageTag: backdropImageTag,
      runTimeTicks: runTimeTicks,
      playbackPositionTicks:
          playbackPositionTicks ?? this.playbackPositionTicks,
      played: played ?? this.played,
      unplayedItemCount: unplayedItemCount ?? this.unplayedItemCount,
      lastPlayedDate:
          clearLastPlayedDate ? null : (lastPlayedDate ?? this.lastPlayedDate),
      originalLanguage: originalLanguage,
      mediaSources: mediaSources,
      mediaStreams: mediaStreams,
    );
  }
}

/// 为剧集详情页挑选「继续观看 / 播放」目标分集：
/// 1. 优先跟随服务端 `/Items/Resume`（已按最近播放倒序）或 `UserData.LastPlayedDate`
///    最新的未看完在播分集；
/// 2. 若用户最近刚把某集完整看完（其 `lastPlayedDate` 晚于任何在播分集），则推进到其后的下一集；
/// 3. 兜底返回第一集未看分集，全看完则返回第 1 集。
JellyfinMediaItem? pickJellyfinSeriesTargetEpisode(
  List<JellyfinMediaItem> episodes, {
  List<JellyfinMediaItem> resumeItems = const <JellyfinMediaItem>[],
}) {
  if (episodes.isEmpty) {
    return null;
  }

  final byId = <String, JellyfinMediaItem>{
    for (final episode in episodes) episode.id: episode,
  };

  DateTime? pickNewerDate(DateTime? a, DateTime? b) {
    if (a == null) return b;
    if (b == null) return a;
    return a.isAfter(b) ? a : b;
  }

  JellyfinMediaItem? pickNextAfterPlayed(int playedIndex) {
    for (var i = playedIndex + 1; i < episodes.length; i++) {
      if (!episodes[i].played) {
        return episodes[i];
      }
    }
    // 全剧已看完但用户正在从中间某集重看时，推进到下一集而非退回第 1 集或更早的旧断点。
    if (playedIndex >= 0 && playedIndex + 1 < episodes.length) {
      return episodes[playedIndex + 1];
    }
    return null;
  }

  JellyfinMediaItem? latestResumeMatch;
  DateTime? latestResumePlayedAt;
  for (final item in resumeItems) {
    final matched = byId[item.id];
    if (matched == null) continue;
    final effectiveTicks = matched.playbackPositionTicks > 0
        ? matched.playbackPositionTicks
        : item.playbackPositionTicks;
    // 重看已看完分集时 Jellyfin 会保留 played=true 同时写入 playbackPositionTicks>0，
    // 因此只要存在非零断点就应视为在播分集；同时合并 resumeItems 中更新的断点与时间。
    if (effectiveTicks > 0) {
      final mergedDate = pickNewerDate(
        matched.lastPlayedDate,
        item.lastPlayedDate,
      );
      final useResumeTicks =
          matched.playbackPositionTicks <= 0 && item.playbackPositionTicks > 0;
      latestResumeMatch = (useResumeTicks || mergedDate != matched.lastPlayedDate)
          ? matched.copyWith(
              playbackPositionTicks: effectiveTicks,
              lastPlayedDate: mergedDate,
            )
          : matched;
      latestResumePlayedAt = mergedDate;
      break;
    }
  }

  JellyfinMediaItem? latestInProgress;
  for (final episode in episodes) {
    if (episode.playbackPositionTicks <= 0) {
      continue;
    }
    if (latestInProgress == null) {
      latestInProgress = episode;
      continue;
    }
    final prevDate = latestInProgress.lastPlayedDate;
    final currDate = episode.lastPlayedDate;
    if (currDate != null && prevDate != null) {
      if (!currDate.isBefore(prevDate)) {
        latestInProgress = episode;
      }
    } else if (currDate != null && prevDate == null) {
      latestInProgress = episode;
    } else if (currDate == null && prevDate == null) {
      // 无时间戳时优先靠后的在播分集，避免永远卡在最早点开的旧集数。
      latestInProgress = episode;
    }
  }

  JellyfinMediaItem? chosenInProgress = latestResumeMatch;
  if (chosenInProgress == null) {
    chosenInProgress = latestInProgress;
  } else if (latestInProgress != null &&
      latestInProgress.id != chosenInProgress.id &&
      latestInProgress.lastPlayedDate != null &&
      latestResumePlayedAt != null &&
      latestInProgress.lastPlayedDate!.isAfter(latestResumePlayedAt)) {
    chosenInProgress = latestInProgress;
  }

  JellyfinMediaItem? latestPlayed;
  int latestPlayedIndex = -1;
  for (var i = 0; i < episodes.length; i++) {
    final episode = episodes[i];
    if (!episode.played ||
        episode.playbackPositionTicks > 0 ||
        episode.lastPlayedDate == null) {
      continue;
    }
    if (latestPlayed == null ||
        !episode.lastPlayedDate!.isBefore(latestPlayed.lastPlayedDate!)) {
      latestPlayed = episode;
      latestPlayedIndex = i;
    }
  }

  if (chosenInProgress != null) {
    final chosenDate = chosenInProgress.lastPlayedDate ?? latestResumePlayedAt;
    if (latestPlayed != null &&
        chosenDate != null &&
        latestPlayed.lastPlayedDate!.isAfter(chosenDate)) {
      final nextEpisode = pickNextAfterPlayed(latestPlayedIndex);
      if (nextEpisode != null) {
        return nextEpisode;
      }
    }
    return chosenInProgress;
  }

  if (latestPlayed != null) {
    final nextEpisode = pickNextAfterPlayed(latestPlayedIndex);
    if (nextEpisode != null) {
      return nextEpisode;
    }
  }

  for (final episode in episodes) {
    if (!episode.played) {
      return episode;
    }
  }
  return episodes.first;
}

class JellyfinLibraryGroup {
  const JellyfinLibraryGroup({
    required this.view,
    this.items = const <JellyfinMediaItem>[],
  });

  final JellyfinLibraryView view;
  final List<JellyfinMediaItem> items;

  factory JellyfinLibraryGroup.fromJson(Map<String, dynamic> json) {
    final viewMap = _asMap(json['view']);
    final view = viewMap != null
        ? JellyfinLibraryView.fromJson(viewMap)
        : const JellyfinLibraryView(id: '', name: '');
    final rawItems = json['items'];
    final items = <JellyfinMediaItem>[];
    if (rawItems is List) {
      for (final entry in rawItems) {
        final itemMap = _asMap(entry);
        if (itemMap == null) continue;
        final parsed = JellyfinMediaItem.fromJson(itemMap);
        if (parsed.id.isNotEmpty) {
          items.add(parsed);
        }
      }
    }
    return JellyfinLibraryGroup(
      view: view,
      items: List<JellyfinMediaItem>.unmodifiable(items),
    );
  }

  /// 序列化为紧凑缓存结构；传入 [maxItems] 可限制单视图落盘条目数，避免大库膨胀。
  Map<String, dynamic> toCacheJson({int? maxItems}) {
    final slice = maxItems != null && items.length > maxItems
        ? items.take(maxItems)
        : items;
    return <String, dynamic>{
      'view': view.toJson(),
      'items': <Map<String, dynamic>>[
        for (final item in slice) item.toCacheJson(),
      ],
    };
  }
}

/// Jellyfin 媒体库冷启动本地缓存快照：按服务器/账号作用域隔离，带过期时间与单视图条数上限。
class JellyfinLibraryCacheSnapshot {
  const JellyfinLibraryCacheSnapshot({
    required this.scope,
    required this.savedAtMs,
    required this.groups,
    this.resumeItems = const <JellyfinMediaItem>[],
    this.selectedViewId,
    this.version = currentVersion,
  });

  static const int currentVersion = 1;
  static const int maxCachedItemsPerView = 40;
  static const int maxCachedResumeItems = 20;
  static const Duration defaultMaxAge = Duration(days: 7);

  final int version;
  final String scope;
  final int savedAtMs;
  final String? selectedViewId;
  final List<JellyfinLibraryGroup> groups;
  final List<JellyfinMediaItem> resumeItems;

  /// 根据候选地址与账号生成稳定作用域键（刻意不含 activeServerUrl，局域网与 Tailscale 切换时仍命中缓存）。
  static String buildScope(JellyfinConfig config) {
    final urls = config.candidateServerUrls
        .map((url) => _stripTrailingSlashes(url).toLowerCase())
        .where((url) => url.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
    final username = config.username.trim().toLowerCase();
    final userId = config.userId.trim();
    return '$username|$userId|${urls.join(',')}';
  }

  String encode({
    int maxItemsPerView = maxCachedItemsPerView,
    int maxResumeItems = maxCachedResumeItems,
  }) {
    final effectiveSelectedViewId =
        selectedViewId != null &&
            groups.any((group) => group.view.id == selectedViewId)
        ? selectedViewId
        : null;
    final resumeSlice = resumeItems.length > maxResumeItems
        ? resumeItems.take(maxResumeItems)
        : resumeItems;
    return jsonEncode(<String, dynamic>{
      'version': version,
      'scope': scope,
      'savedAtMs': savedAtMs,
      if (effectiveSelectedViewId != null)
        'selectedViewId': effectiveSelectedViewId,
      'groups': <Map<String, dynamic>>[
        for (final group in groups)
          group.toCacheJson(maxItems: maxItemsPerView),
      ],
      if (resumeItems.isNotEmpty)
        'resumeItems': <Map<String, dynamic>>[
          for (final item in resumeSlice) item.toCacheJson(),
        ],
    });
  }

  /// 解析并校验缓存快照；损坏、版本不符、作用域不一致、超时或无有效分组时返回 null。
  static JellyfinLibraryCacheSnapshot? tryDecode(
    String raw, {
    required String expectedScope,
    DateTime? now,
    Duration maxAge = defaultMaxAge,
  }) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || expectedScope.isEmpty) {
      return null;
    }
    try {
      final decoded = jsonDecode(trimmed);
      final map = _asMap(decoded);
      if (map == null) return null;

      final version = _asInt(map['version'], -1);
      if (version != currentVersion) return null;

      final scope = _asString(map['scope']);
      if (scope != expectedScope) return null;

      final savedAtMs = _asInt(map['savedAtMs'], -1);
      if (savedAtMs <= 0) return null;

      final nowMs = (now ?? DateTime.now()).millisecondsSinceEpoch;
      final ageMs = nowMs - savedAtMs;
      if (ageMs < -const Duration(hours: 24).inMilliseconds ||
          ageMs > maxAge.inMilliseconds) {
        return null;
      }

      final rawGroups = map['groups'];
      if (rawGroups is! List) return null;
      final groups = <JellyfinLibraryGroup>[];
      for (final entry in rawGroups) {
        final groupMap = _asMap(entry);
        if (groupMap == null) continue;
        final group = JellyfinLibraryGroup.fromJson(groupMap);
        if (group.view.id.isNotEmpty) {
          groups.add(group);
        }
      }
      if (groups.isEmpty) return null;

      final resumeItems = <JellyfinMediaItem>[];
      final rawResumeItems = map['resumeItems'];
      if (rawResumeItems is List) {
        for (final entry in rawResumeItems) {
          final itemMap = _asMap(entry);
          if (itemMap == null) continue;
          final parsed = JellyfinMediaItem.fromJson(itemMap);
          if (parsed.id.isNotEmpty) {
            resumeItems.add(parsed);
          }
        }
      }

      final rawSelectedViewId = _asNullableString(map['selectedViewId']);
      final selectedViewId =
          rawSelectedViewId != null &&
              groups.any((group) => group.view.id == rawSelectedViewId)
          ? rawSelectedViewId
          : null;

      return JellyfinLibraryCacheSnapshot(
        version: version,
        scope: scope,
        savedAtMs: savedAtMs,
        selectedViewId: selectedViewId,
        groups: List<JellyfinLibraryGroup>.unmodifiable(groups),
        resumeItems: List<JellyfinMediaItem>.unmodifiable(resumeItems),
      );
    } catch (_) {
      return null;
    }
  }
}

class JellyfinPlayableItem {
  const JellyfinPlayableItem({
    required this.itemId,
    required this.title,
    this.seriesId,
    this.seriesName,
    this.seasonNumber,
    this.episodeNumber,
    this.productionYear,
    this.coverUrl,
    this.runTimeTicks = 0,
    this.resumePositionTicks = 0,
    this.isMovie = false,
  });

  final String itemId;
  final String title;
  final String? seriesId;
  final String? seriesName;
  final int? seasonNumber;
  final int? episodeNumber;
  final int? productionYear;
  final String? coverUrl;
  final int runTimeTicks;
  final int resumePositionTicks;
  final bool isMovie;

  factory JellyfinPlayableItem.fromMediaItem(
    JellyfinMediaItem item, {
    String? coverUrl,
  }) {
    return JellyfinPlayableItem(
      itemId: item.id,
      title: item.name,
      seriesId: item.seriesId,
      seriesName: item.seriesName,
      seasonNumber: item.seasonNumber,
      episodeNumber: item.episodeNumber,
      productionYear: item.productionYear,
      coverUrl: coverUrl,
      runTimeTicks: item.runTimeTicks,
      resumePositionTicks: item.playbackPositionTicks,
      isMovie: item.isMovie,
    );
  }

  Duration get duration => jellyfinTicksToDuration(runTimeTicks);
  Duration get resumePosition => jellyfinTicksToDuration(resumePositionTicks);

  String get episodeLabel {
    final trimmedTitle = title.trim();
    if (isMovie) {
      return trimmedTitle;
    }
    final code = _formatEpisodeCode(seasonNumber, episodeNumber);
    if (code.isEmpty) {
      return trimmedTitle;
    }
    if (trimmedTitle.isEmpty) {
      return code;
    }
    if (trimmedTitle.toLowerCase().contains(code.toLowerCase())) {
      return trimmedTitle;
    }
    return '$code $trimmedTitle';
  }

  String get shortLabel {
    final trimmedTitle = title.trim();
    if (isMovie) {
      return trimmedTitle;
    }
    if (seasonNumber != null &&
        seasonNumber! >= 0 &&
        episodeNumber != null &&
        episodeNumber! >= 0) {
      return _formatEpisodeCode(seasonNumber, episodeNumber);
    }
    if (episodeNumber != null && episodeNumber! >= 0) {
      return '第 $episodeNumber 集';
    }
    return trimmedTitle;
  }

  String get displayBarTitle {
    final trimmedTitle = title.trim();
    final trimmedSeries = seriesName?.trim() ?? '';
    final label = episodeLabel;
    if (isMovie || trimmedSeries.isEmpty) {
      return label.isNotEmpty ? label : trimmedTitle;
    }
    if (trimmedTitle.isEmpty) {
      final code = _formatEpisodeCode(seasonNumber, episodeNumber);
      return code.isEmpty ? trimmedSeries : '$trimmedSeries · $code';
    }
    if (trimmedTitle.toLowerCase().startsWith(trimmedSeries.toLowerCase())) {
      return trimmedTitle;
    }
    return '$trimmedSeries · $label';
  }

  JellyfinPlayableItem copyWith({
    String? coverUrl,
    int? resumePositionTicks,
  }) {
    return JellyfinPlayableItem(
      itemId: itemId,
      title: title,
      seriesId: seriesId,
      seriesName: seriesName,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
      coverUrl: coverUrl ?? this.coverUrl,
      runTimeTicks: runTimeTicks,
      resumePositionTicks: resumePositionTicks ?? this.resumePositionTicks,
      isMovie: isMovie,
    );
  }
}

class JellyfinExternalSubtitle {
  const JellyfinExternalSubtitle({
    required this.url,
    required this.title,
    this.language = '',
    this.codec = '',
    this.isDefault = false,
    this.streamIndex,
  });

  final String url;
  final String title;
  final String language;
  final String codec;
  final bool isDefault;
  final int? streamIndex;
}

class JellyfinAudioStream {
  const JellyfinAudioStream({
    required this.index,
    required this.orderIndex,
    this.language = '',
    this.title = '',
    this.rawTitle = '',
    this.codec = '',
    this.channels = '',
    this.isDefault = false,
  });

  final int index;
  final int orderIndex;
  final String language;
  final String title;
  final String rawTitle;
  final String codec;
  final String channels;
  final bool isDefault;
}

/// Transcode bitrate/resolution tiers shown ONLY when Jellyfin is transcoding.
enum JellyfinTranscodeQuality {
  auto(
    label: '自动 · 20 Mbps',
    shortLabel: '转码 · 自动',
    maxBitrate: 20000000,
    maxHeight: null,
  ),
  p1080High(
    label: '1080p · 12 Mbps',
    shortLabel: '1080p 高',
    maxBitrate: 12000000,
    maxHeight: 1080,
  ),
  p1080(
    label: '1080p · 8 Mbps',
    shortLabel: '1080p',
    maxBitrate: 8000000,
    maxHeight: 1080,
  ),
  p720(
    label: '720p · 4 Mbps',
    shortLabel: '720p',
    maxBitrate: 4000000,
    maxHeight: 720,
  ),
  p480(
    label: '480p · 1.5 Mbps',
    shortLabel: '480p',
    maxBitrate: 1500000,
    maxHeight: 480,
  );

  const JellyfinTranscodeQuality({
    required this.label,
    required this.shortLabel,
    required this.maxBitrate,
    required this.maxHeight,
  });

  final String label;
  final String shortLabel;
  final int maxBitrate;
  final int? maxHeight;
}

class JellyfinResolvedPlayback {
  const JellyfinResolvedPlayback({
    required this.itemId,
    required this.mediaSourceId,
    required this.playSessionId,
    this.directStreamUrl,
    this.transcodeHlsUrl,
    this.preferDirectPlay = true,
    this.httpHeaders = const <String, String>{},
    this.externalSubtitles = const <JellyfinExternalSubtitle>[],
    this.audioStreams = const <JellyfinAudioStream>[],
    this.originalLanguage,
    this.resumeOffsetSeconds = 0,
    this.runTimeTicks = 0,
    this.bypassProxy = false,
    this.coverUrl,
  });

  final String itemId;
  final String mediaSourceId;
  final String playSessionId;
  final String? directStreamUrl;
  final String? transcodeHlsUrl;
  final bool preferDirectPlay;
  final Map<String, String> httpHeaders;
  final List<JellyfinExternalSubtitle> externalSubtitles;
  final List<JellyfinAudioStream> audioStreams;
  final String? originalLanguage;
  final int resumeOffsetSeconds;
  final int runTimeTicks;
  final bool bypassProxy;
  final String? coverUrl;

  bool get primaryIsDirectPlay =>
      preferDirectPlay &&
      directStreamUrl != null &&
      directStreamUrl!.isNotEmpty;

  String get primaryUrl {
    if (primaryIsDirectPlay) {
      return directStreamUrl!;
    }
    if (transcodeHlsUrl != null && transcodeHlsUrl!.isNotEmpty) {
      return transcodeHlsUrl!;
    }
    return directStreamUrl ?? '';
  }

  String? get fallbackTranscodeUrl {
    if (!primaryIsDirectPlay) {
      return null;
    }
    if (transcodeHlsUrl == null || transcodeHlsUrl!.isEmpty) {
      return null;
    }
    return transcodeHlsUrl;
  }
}

class JellyfinPlaybackSession {
  const JellyfinPlaybackSession({
    required this.itemId,
    required this.mediaSourceId,
    required this.playSessionId,
    required this.playMethod,
    this.runTimeTicks = 0,
    required this.isDirectPlay,
  });

  final String itemId;
  final String mediaSourceId;
  final String playSessionId;
  final String playMethod;
  final int runTimeTicks;
  final bool isDirectPlay;

  JellyfinPlaybackSession copyWith({
    String? playMethod,
    int? runTimeTicks,
    bool? isDirectPlay,
  }) {
    return JellyfinPlaybackSession(
      itemId: itemId,
      mediaSourceId: mediaSourceId,
      playSessionId: playSessionId,
      playMethod: playMethod ?? this.playMethod,
      runTimeTicks: runTimeTicks ?? this.runTimeTicks,
      isDirectPlay: isDirectPlay ?? this.isDirectPlay,
    );
  }
}

String _formatEpisodeCode(int? seasonNumber, int? episodeNumber) {
  if (episodeNumber == null || episodeNumber < 0) {
    return '';
  }
  final ep = episodeNumber.toString().padLeft(2, '0');
  if (seasonNumber != null && seasonNumber >= 0) {
    final season = seasonNumber.toString().padLeft(2, '0');
    return 'S${season}E$ep';
  }
  return 'E$ep';
}

String _asString(Object? value, [String fallback = '']) {
  if (value is String) {
    return value;
  }
  if (value is num || value is bool) {
    return value.toString();
  }
  return fallback;
}

String? _asNullableString(Object? value) {
  if (value is String) {
    return value.isNotEmpty ? value : null;
  }
  if (value is num || value is bool) {
    return value.toString();
  }
  return null;
}

DateTime? _asNullableDateTime(Object? value) {
  if (value is DateTime) {
    return value.toUtc();
  }
  if (value is String) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    return DateTime.tryParse(trimmed)?.toUtc();
  }
  return null;
}

int _asInt(Object? value, [int fallback = 0]) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  if (value is String) {
    return int.tryParse(value.trim()) ?? fallback;
  }
  return fallback;
}

int _asNonNegativeInt(Object? value) {
  final parsed = _asInt(value);
  return parsed < 0 ? 0 : parsed;
}

int? _asNullableInt(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  if (value is String) {
    return int.tryParse(value.trim());
  }
  return null;
}

double? _asNullableDouble(Object? value) {
  if (value is double) {
    return value;
  }
  if (value is num) {
    return value.toDouble();
  }
  if (value is String) {
    return double.tryParse(value.trim());
  }
  return null;
}

bool _asBool(Object? value, [bool fallback = false]) {
  if (value is bool) {
    return value;
  }
  if (value is String) {
    final normalized = value.trim().toLowerCase();
    if (normalized == 'true') return true;
    if (normalized == 'false') return false;
  }
  if (value is num) {
    return value != 0;
  }
  return fallback;
}

Map<String, dynamic>? _asMap(Object? value) {
  if (value is Map<String, dynamic>) {
    return value;
  }
  if (value is Map) {
    return value.map((key, val) => MapEntry(key.toString(), val));
  }
  return null;
}

List<JellyfinMediaStream> _parseMediaStreams(Object? raw) {
  if (raw is! List) {
    return const <JellyfinMediaStream>[];
  }
  final result = <JellyfinMediaStream>[];
  for (final item in raw) {
    final map = _asMap(item);
    if (map != null) {
      result.add(JellyfinMediaStream.fromJson(map));
    }
  }
  return List<JellyfinMediaStream>.unmodifiable(result);
}

List<JellyfinMediaSource> _parseMediaSources(Object? raw) {
  if (raw is! List) {
    return const <JellyfinMediaSource>[];
  }
  final result = <JellyfinMediaSource>[];
  for (final item in raw) {
    final map = _asMap(item);
    if (map != null) {
      result.add(JellyfinMediaSource.fromJson(map));
    }
  }
  return List<JellyfinMediaSource>.unmodifiable(result);
}

String _stripTrailingSlashes(String raw) {
  var value = raw.trim();
  while (value.endsWith('/')) {
    value = value.substring(0, value.length - 1);
  }
  return value;
}

bool _stringListEquals(List<String> a, List<String> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
