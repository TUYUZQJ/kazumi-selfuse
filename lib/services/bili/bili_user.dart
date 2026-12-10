// B 站用户空间（个人资料、公开关系统计与投稿视频列表）数据模型及服务层。
//
// 接口路径与字段规范参考 SocialSisterYi/bilibili-API-collect（Web API 规范）：
// - `/x/space/wbi/acc/info`（用户空间详细信息，需 WBI 签名与 buvid3）
// - `/x/relation/stat`（公开粉丝数/关注数统计）
// - `/x/space/wbi/arc/search`（用户投稿视频列表，需 WBI 签名与 buvid3）

import 'package:dio/dio.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_models.dart';

int _asInt(dynamic value, [int fallback = 0]) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return fallback;
    return int.tryParse(trimmed) ??
        double.tryParse(trimmed)?.toInt() ??
        fallback;
  }
  return fallback;
}

int? _asNullableInt(dynamic value) {
  if (value == null) return null;
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return null;
    return int.tryParse(trimmed) ?? double.tryParse(trimmed)?.toInt();
  }
  return null;
}

String _asString(dynamic value, [String fallback = '']) {
  if (value == null) return fallback;
  if (value is String) return value;
  return value.toString();
}

bool _asBool(dynamic value, [bool fallback = false]) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    final lower = value.trim().toLowerCase();
    if (lower == 'true' || lower == '1') return true;
    if (lower == 'false' || lower == '0') return false;
  }
  return fallback;
}

Map<String, dynamic> _asMap(dynamic value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) {
    return value.map((k, v) => MapEntry(k.toString(), v));
  }
  return const <String, dynamic>{};
}

List<dynamic> _asList(dynamic value) {
  if (value is List) return value;
  return const <dynamic>[];
}

/// B 站用户空间个人资料模型。
class BiliUserProfile {
  const BiliUserProfile({
    required this.mid,
    required this.name,
    this.face = '',
    this.sign = '',
    this.level = 0,
    this.sex = '',
    this.topPhoto = '',
    this.officialTitle = '',
    this.officialDesc = '',
    this.isVip = false,
    this.vipLabel = '',
    this.follower,
    this.following,
    this.isFollowed = false,
    this.isPartial = false,
  });

  final int mid;
  final String name;
  final String face;
  final String sign;
  final int level;
  final String sex;
  final String topPhoto;
  final String officialTitle;
  final String officialDesc;
  final bool isVip;
  final String vipLabel;

  /// 粉丝数（可空，接口缺失或受限时界面兜底展示 `--`）。
  final int? follower;

  /// 关注数（可空，接口缺失或受限时界面兜底展示 `--`）。
  final int? following;

  final bool isFollowed;

  /// 当未登录导致 `acc/info` 受限或字段缺失、由兜底构造时为 `true`。
  final bool isPartial;

  factory BiliUserProfile.fromAccInfoJson(
    Map<String, dynamic> data, {
    int? fallbackMid,
    String? fallbackName,
    String? fallbackFace,
    int? follower,
    int? following,
    bool isPartial = false,
  }) {
    final parsedMid = _asInt(data['mid']);
    final resolvedMid = parsedMid > 0 ? parsedMid : (fallbackMid ?? 0);

    final rawName = _asString(data['name']).trim();
    final safeFallbackName = (fallbackName ?? '').trim();
    final resolvedName = rawName.isNotEmpty
        ? rawName
        : (safeFallbackName.isNotEmpty
              ? safeFallbackName
              : (resolvedMid > 0 ? 'UID $resolvedMid' : ''));

    final rawFace = normalizeBiliImageUrl(_asString(data['face']));
    final resolvedFace = rawFace.isNotEmpty
        ? rawFace
        : normalizeBiliImageUrl(fallbackFace);

    final levelInfo = _asMap(data['level_info']);
    final resolvedLevel = _asInt(
      data['level'],
      _asInt(levelInfo['current_level']),
    );

    final official = _asMap(data['official']);
    final vip = _asMap(data['vip']);
    final vipLabelMap = _asMap(vip['label']);
    final vipType = _asInt(vip['type']);
    final vipStatus = _asInt(vip['status']);
    final isVip = vipStatus == 1 && vipType > 0;

    final resolvedFollower =
        follower ??
        _asNullableInt(data['follower']) ??
        _asNullableInt(data['fans']);
    final resolvedFollowing =
        following ?? _asNullableInt(data['following']);

    return BiliUserProfile(
      mid: resolvedMid,
      name: resolvedName,
      face: resolvedFace,
      sign: _asString(data['sign']).trim(),
      level: resolvedLevel,
      sex: _asString(data['sex']).trim(),
      topPhoto: normalizeBiliImageUrl(_asString(data['top_photo'])),
      officialTitle: _asString(official['title']).trim(),
      officialDesc: _asString(official['desc']).trim(),
      isVip: isVip,
      vipLabel: _asString(vipLabelMap['text']).trim(),
      follower: resolvedFollower,
      following: resolvedFollowing,
      isFollowed: _asBool(data['is_followed']),
      isPartial: isPartial,
    );
  }
}

/// B 站用户公开关系统计（来自 `/x/relation/stat`）。
class BiliUserRelationStat {
  const BiliUserRelationStat({
    required this.mid,
    required this.following,
    required this.follower,
  });

  final int mid;
  final int following;
  final int follower;

  factory BiliUserRelationStat.fromJson(Map<String, dynamic> json) {
    return BiliUserRelationStat(
      mid: _asInt(json['mid']),
      following: _asInt(json['following']),
      follower: _asInt(json['follower']),
    );
  }
}

/// B 站用户投稿视频分页结果（来自 `/x/space/wbi/arc/search`）。
class BiliUserArchivePage {
  const BiliUserArchivePage({
    required this.items,
    required this.page,
    required this.pageSize,
    required this.totalCount,
  });

  final List<BiliVideoSummary> items;
  final int page;
  final int pageSize;
  final int totalCount;

  bool get hasMore => items.isNotEmpty && page * pageSize < totalCount;

  factory BiliUserArchivePage.fromArcSearchJson(
    Map<String, dynamic> data, {
    int fallbackPage = 1,
    int fallbackPageSize = 20,
    String? fallbackOwnerFace,
  }) {
    final listMap = _asMap(data['list']);
    final rawVlist = _asList(listMap['vlist']);
    final pageMap = _asMap(data['page']);
    final normalizedFace = normalizeBiliImageUrl(fallbackOwnerFace);

    final items = <BiliVideoSummary>[];
    for (final entry in rawVlist) {
      if (entry is! Map) {
        continue;
      }
      final map = _asMap(entry);
      items.add(
        BiliVideoSummary(
          aid: _asInt(map['aid']),
          bvid: _asString(map['bvid']).trim(),
          title: stripBiliHtmlTags(_asString(map['title'])),
          cover: normalizeBiliImageUrl(_asString(map['pic'])),
          duration: parseBiliDurationSeconds(map['length'] ?? map['duration']),
          pubdate: _asInt(map['created'], _asInt(map['pubdate'])),
          desc: _asString(map['description']).trim(),
          owner: BiliOwner(
            mid: _asInt(map['mid']),
            name: _asString(map['author']).trim(),
            face: normalizedFace,
          ),
          stat: BiliVideoStat(
            // 注意：B 站部分投稿的 play 字段会返回字符串 "--"，此处安全降级为 0。
            view: _asInt(map['play']),
            danmaku: _asInt(map['video_review']),
            reply: _asInt(map['comment']),
          ),
        ),
      );
    }

    final parsedPage = _asInt(pageMap['pn'], fallbackPage);
    final parsedPageSize = _asInt(pageMap['ps'], fallbackPageSize);
    final resolvedPage = parsedPage > 0 ? parsedPage : fallbackPage;
    final resolvedPageSize = parsedPageSize > 0
        ? parsedPageSize
        : fallbackPageSize;
    final resolvedTotal = _asNullableInt(pageMap['count']) ?? items.length;

    return BiliUserArchivePage(
      items: List<BiliVideoSummary>.unmodifiable(items),
      page: resolvedPage,
      pageSize: resolvedPageSize,
      totalCount: resolvedTotal < 0 ? 0 : resolvedTotal,
    );
  }
}

/// B 站用户空间接口服务（复用共享 [BiliClient] 与 WBI 签名能力）。
class BiliUserService {
  BiliUserService(this._client);

  static const String accInfoEndpoint =
      '${BiliClient.apiBaseUrl}/x/space/wbi/acc/info';
  static const String relationStatEndpoint =
      '${BiliClient.apiBaseUrl}/x/relation/stat';
  static const String archiveSearchEndpoint =
      '${BiliClient.apiBaseUrl}/x/space/wbi/arc/search';

  final BiliClient _client;

  /// 获取用户公开关注数与粉丝数（`/x/relation/stat`）。
  Future<BiliUserRelationStat> fetchRelationStat({
    required int mid,
    CancelToken? cancelToken,
  }) async {
    if (mid <= 0) {
      throw const BiliException(
        kind: BiliErrorKind.badRequest,
        message: '用户 UID 无效',
      );
    }
    final data = await _client.getJson(
      relationStatEndpoint,
      queryParameters: <String, Object?>{'vmid': mid},
      referer: 'https://space.bilibili.com/$mid/',
      cancelToken: cancelToken,
    );
    if (data is! Map) {
      throw const BiliException(
        kind: BiliErrorKind.parseError,
        message: '用户关系统计响应格式异常',
      );
    }
    return BiliUserRelationStat.fromJson(_asMap(data));
  }

  /// 并发拉取用户空间详细资料与公开粉丝/关注统计，并对未登录/风控受限场景做优雅兜底。
  Future<BiliUserProfile> fetchUserInfo({
    required int mid,
    String? fallbackName,
    String? fallbackFace,
    CancelToken? cancelToken,
  }) async {
    if (mid <= 0) {
      throw const BiliException(
        kind: BiliErrorKind.badRequest,
        message: '用户 UID 无效',
      );
    }

    final accFuture = _fetchAccInfoMap(mid: mid, cancelToken: cancelToken)
        .then<(Map<String, dynamic>?, Object?, StackTrace?)>(
          (value) => (value, null, null),
          onError: (Object error, StackTrace stackTrace) =>
              (null, error, stackTrace),
        );
    final statFuture = fetchRelationStat(mid: mid, cancelToken: cancelToken)
        .then<(BiliUserRelationStat?, Object?)>(
          (value) => (value, null),
          onError: (Object error, StackTrace _) => (null, error),
        );

    final results = await Future.wait<Object?>([accFuture, statFuture]);
    final (accData, accError, accStack) =
        results[0] as (Map<String, dynamic>?, Object?, StackTrace?);
    final (stat, _) = results[1] as (BiliUserRelationStat?, Object?);

    // 若 acc/info 成功而 relation/stat 失败，仍返回完整资料（follower/following 可为空或走后备字段）。
    if (accData != null) {
      return BiliUserProfile.fromAccInfoJson(
        accData,
        fallbackMid: mid,
        fallbackName: fallbackName,
        fallbackFace: fallbackFace,
        follower: stat?.follower,
        following: stat?.following,
        isPartial: false,
      );
    }

    // 未登录 / 风控 / 权限受限时，只要拿到公开统计或游客态具备入口兜底昵称，就构造部分资料继续浏览。
    final isRestricted =
        accError is BiliException &&
        (accError.kind == BiliErrorKind.unauthorized ||
            accError.kind == BiliErrorKind.riskControl ||
            accError.kind == BiliErrorKind.forbidden);

    final trimmedFallbackName = (fallbackName ?? '').trim();
    final hasGuestFallbackIdentity =
        !_client.currentCredentials.isLoggedIn &&
        trimmedFallbackName.isNotEmpty;

    if (isRestricted && (stat != null || hasGuestFallbackIdentity)) {
      return BiliUserProfile(
        mid: mid,
        name: trimmedFallbackName.isNotEmpty ? trimmedFallbackName : 'UID $mid',
        face: normalizeBiliImageUrl(fallbackFace),
        follower: stat?.follower,
        following: stat?.following,
        isPartial: true,
      );
    }

    if (accError != null) {
      Error.throwWithStackTrace(accError, accStack ?? StackTrace.current);
    }
    throw const BiliException(
      kind: BiliErrorKind.parseError,
      message: '用户资料响应格式异常',
    );
  }

  Future<Map<String, dynamic>> _fetchAccInfoMap({
    required int mid,
    CancelToken? cancelToken,
  }) async {
    final data = await _client.getJson(
      accInfoEndpoint,
      queryParameters: <String, Object?>{'mid': mid},
      signWbi: true,
      requireBuvid3: true,
      referer: 'https://space.bilibili.com/$mid/',
      cancelToken: cancelToken,
    );
    if (data is! Map) {
      throw const BiliException(
        kind: BiliErrorKind.parseError,
        message: '用户资料响应格式异常',
      );
    }
    return _asMap(data);
  }

  /// 分页获取用户投稿视频列表（`/x/space/wbi/arc/search`，自动携带 WBI 签名与 `buvid3`）。
  Future<BiliUserArchivePage> fetchUserVideos({
    required int mid,
    int page = 1,
    int pageSize = 20,
    String order = 'pubdate',
    String? fallbackOwnerFace,
    CancelToken? cancelToken,
  }) async {
    if (mid <= 0) {
      throw const BiliException(
        kind: BiliErrorKind.badRequest,
        message: '用户 UID 无效',
      );
    }
    final safePage = page < 1 ? 1 : page;
    final safePageSize = pageSize < 1 ? 20 : pageSize;
    final data = await _client.getJson(
      archiveSearchEndpoint,
      queryParameters: <String, Object?>{
        'mid': mid,
        'pn': safePage,
        'ps': safePageSize,
        'order': order,
      },
      signWbi: true,
      requireBuvid3: true,
      referer: 'https://space.bilibili.com/$mid/video',
      cancelToken: cancelToken,
    );
    if (data is! Map) {
      return BiliUserArchivePage(
        items: const <BiliVideoSummary>[],
        page: safePage,
        pageSize: safePageSize,
        totalCount: 0,
      );
    }
    return BiliUserArchivePage.fromArcSearchJson(
      _asMap(data),
      fallbackPage: safePage,
      fallbackPageSize: safePageSize,
      fallbackOwnerFace: fallbackOwnerFace,
    );
  }
}
