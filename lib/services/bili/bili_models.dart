// B 站数据模型与清晰度权限策略。
//
// 接口字段定义与 PCDN/MCDN 线路降权策略参考以下开源资料（均为 GPL-3.0 或社区文档）：
// - SocialSisterYi/bilibili-API-collect（Web API 规范）
// - guozhigq/pilipala（Copyright (c) guozhigq, GPL-3.0）
// - CKopoer/BiliSail（Copyright (c) CKopoer, GPL-3.0）

import 'package:kazumi/modules/danmaku/danmaku_module.dart';
import 'package:kazumi/utils/danmaku.dart';

/// 规范化 B 站图片 URL（补全协议头并统一使用 HTTPS）。
String normalizeBiliImageUrl(String? raw) {
  final trimmed = (raw ?? '').trim();
  if (trimmed.isEmpty) {
    return '';
  }
  if (trimmed.startsWith('//')) {
    return 'https:$trimmed';
  }
  if (trimmed.startsWith('http://')) {
    return 'https://${trimmed.substring(7)}';
  }
  return trimmed;
}

/// 去除 B 站搜索结果中的高亮 HTML 标签并还原常见实体。
String stripBiliHtmlTags(String raw) {
  if (raw.isEmpty) {
    return '';
  }
  final withoutTags = raw.replaceAll(RegExp(r'<[^>]*>'), '');
  return unescapeBiliXmlEntities(withoutTags).trim();
}

/// 还原 XML/HTML 字符实体（含命名实体与数字字符引用）。
String unescapeBiliXmlEntities(String raw) {
  if (!raw.contains('&')) {
    return raw;
  }
  var result = raw
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&#39;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&nbsp;', ' ');
  result = result.replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
    final code = int.tryParse(m.group(1)!, radix: 16);
    if (code == null || code <= 0 || code > 0x10FFFF) {
      return m.group(0)!;
    }
    return String.fromCharCode(code);
  });
  result = result.replaceAllMapped(RegExp(r'&#([0-9]+);'), (m) {
    final code = int.tryParse(m.group(1)!);
    if (code == null || code <= 0 || code > 0x10FFFF) {
      return m.group(0)!;
    }
    return String.fromCharCode(code);
  });
  // 最后还原 &amp;，避免二次解义（例如 &amp;lt;）。
  return result.replaceAll('&amp;', '&');
}

/// 解析 B 站时长字段（兼容整型秒数与 `"12:34"` / `"1:02:03"` 格式字符串）。
int parseBiliDurationSeconds(dynamic raw) {
  if (raw is int) {
    return raw < 0 ? 0 : raw;
  }
  if (raw is num) {
    final value = raw.round();
    return value < 0 ? 0 : value;
  }
  if (raw is String) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return 0;
    }
    final direct = int.tryParse(trimmed);
    if (direct != null) {
      return direct < 0 ? 0 : direct;
    }
    final parts = trimmed.split(':');
    var total = 0;
    for (final part in parts) {
      final value = int.tryParse(part.trim());
      if (value == null || value < 0) {
        return 0;
      }
      total = total * 60 + value;
    }
    return total;
  }
  return 0;
}

int _asInt(dynamic value, [int fallback = 0]) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return fallback;
    return int.tryParse(trimmed) ?? double.tryParse(trimmed)?.toInt() ?? fallback;
  }
  return fallback;
}

double _asDouble(dynamic value, [double fallback = 0]) {
  if (value is double) return value;
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value.trim()) ?? fallback;
  return fallback;
}

String _asString(dynamic value, [String fallback = '']) {
  if (value == null) return fallback;
  if (value is String) return value;
  return value.toString();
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

// ============================================================================
// 账号与认证模型
// ============================================================================

/// B 站登录凭据（仅存本机，严禁输出到日志、异常信息或跨设备备份）。
class BiliCredentials {
  const BiliCredentials({
    this.sessdata = '',
    this.biliJct = '',
    this.dedeUserId = '',
    this.dedeUserIdCkMd5 = '',
    this.buvid3 = '',
    this.refreshToken = '',
  });

  static const empty = BiliCredentials();

  final String sessdata;
  final String biliJct;
  final String dedeUserId;
  final String dedeUserIdCkMd5;
  final String buvid3;
  final String refreshToken;

  /// 是否已具备有效登录 Cookie。
  bool get isLoggedIn => sessdata.trim().isNotEmpty;

  /// 是否已持有设备标识 `buvid3`。
  bool get hasBuvid3 => buvid3.trim().isNotEmpty;

  /// 返回全部非空敏感值，供脱敏工具统一替换。
  List<String> get secretValues => <String>[
    if (sessdata.trim().isNotEmpty) sessdata.trim(),
    if (biliJct.trim().isNotEmpty) biliJct.trim(),
    if (dedeUserId.trim().isNotEmpty) dedeUserId.trim(),
    if (dedeUserIdCkMd5.trim().isNotEmpty) dedeUserIdCkMd5.trim(),
    if (buvid3.trim().isNotEmpty) buvid3.trim(),
    if (refreshToken.trim().isNotEmpty) refreshToken.trim(),
  ];

  /// 构造 HTTP `Cookie` 请求头（仅用于网络请求，禁止日志打印）。
  String toCookieHeader() {
    final pairs = <String>[];
    if (sessdata.trim().isNotEmpty) {
      pairs.add('SESSDATA=${sessdata.trim()}');
    }
    if (biliJct.trim().isNotEmpty) {
      pairs.add('bili_jct=${biliJct.trim()}');
    }
    if (dedeUserId.trim().isNotEmpty) {
      pairs.add('DedeUserID=${dedeUserId.trim()}');
    }
    if (dedeUserIdCkMd5.trim().isNotEmpty) {
      pairs.add('DedeUserID__ckMd5=${dedeUserIdCkMd5.trim()}');
    }
    if (buvid3.trim().isNotEmpty) {
      pairs.add('buvid3=${buvid3.trim()}');
    }
    return pairs.join('; ');
  }

  /// 清除登录态但保留 `buvid3`，退回游客态时仍可正常搜索。
  BiliCredentials clearAuthKeepBuvid() {
    return BiliCredentials(buvid3: buvid3);
  }

  BiliCredentials copyWith({
    String? sessdata,
    String? biliJct,
    String? dedeUserId,
    String? dedeUserIdCkMd5,
    String? buvid3,
    String? refreshToken,
  }) {
    return BiliCredentials(
      sessdata: sessdata ?? this.sessdata,
      biliJct: biliJct ?? this.biliJct,
      dedeUserId: dedeUserId ?? this.dedeUserId,
      dedeUserIdCkMd5: dedeUserIdCkMd5 ?? this.dedeUserIdCkMd5,
      buvid3: buvid3 ?? this.buvid3,
      refreshToken: refreshToken ?? this.refreshToken,
    );
  }

  @override
  String toString() =>
      'BiliCredentials(isLoggedIn: $isLoggedIn, hasJct: ${biliJct.isNotEmpty}, '
      'hasUid: ${dedeUserId.isNotEmpty}, hasBuvid3: $hasBuvid3)';
}

/// B 站用户信息（来自 `/x/web-interface/nav`）。
class BiliUserInfo {
  const BiliUserInfo({
    required this.mid,
    required this.uname,
    required this.face,
    required this.level,
    required this.isLogin,
    required this.vipType,
    required this.vipStatus,
    this.vipLabel = '',
    this.wbiImgKey = '',
    this.wbiSubKey = '',
  });

  final int mid;
  final String uname;
  final String face;
  final int level;
  final bool isLogin;

  /// 会员类型：0=无，1=月度大会员，2=年度及以上大会员。
  final int vipType;

  /// 会员状态：0=无/已过期，1=有效。
  final int vipStatus;
  final String vipLabel;
  final String wbiImgKey;
  final String wbiSubKey;

  /// 是否为有效大会员。
  bool get isVip => isLogin && vipStatus == 1 && vipType > 0;

  factory BiliUserInfo.fromNavJson(Map<String, dynamic> data) {
    final levelInfo = _asMap(data['level_info']);
    final vip = _asMap(data['vip']);
    final vipLabelMap = _asMap(vip['label']);
    final wbiImg = _asMap(data['wbi_img']);
    return BiliUserInfo(
      mid: _asInt(data['mid']),
      uname: _asString(data['uname']),
      face: normalizeBiliImageUrl(_asString(data['face'])),
      level: _asInt(levelInfo['current_level']),
      isLogin: data['isLogin'] == true,
      vipType: _asInt(data['vipType'], _asInt(vip['type'])),
      vipStatus: _asInt(data['vipStatus'], _asInt(vip['status'])),
      vipLabel: _asString(vipLabelMap['text']),
      wbiImgKey: _extractWbiKeyFromUrl(_asString(wbiImg['img_url'])),
      wbiSubKey: _extractWbiKeyFromUrl(_asString(wbiImg['sub_url'])),
    );
  }

  factory BiliUserInfo.fromJson(Map<String, dynamic> json) {
    return BiliUserInfo(
      mid: _asInt(json['mid']),
      uname: _asString(json['uname']),
      face: normalizeBiliImageUrl(_asString(json['face'])),
      level: _asInt(json['level']),
      isLogin: json['isLogin'] == true,
      vipType: _asInt(json['vipType']),
      vipStatus: _asInt(json['vipStatus']),
      vipLabel: _asString(json['vipLabel']),
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'mid': mid,
      'uname': uname,
      'face': face,
      'level': level,
      'isLogin': isLogin,
      'vipType': vipType,
      'vipStatus': vipStatus,
      'vipLabel': vipLabel,
    };
  }

  static String _extractWbiKeyFromUrl(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) {
      return '';
    }
    final lastSlash = trimmed.lastIndexOf('/');
    final fileName = lastSlash >= 0 ? trimmed.substring(lastSlash + 1) : trimmed;
    final dotIndex = fileName.indexOf('.');
    return dotIndex >= 0 ? fileName.substring(0, dotIndex) : fileName;
  }

  @override
  String toString() =>
      'BiliUserInfo(mid: $mid, uname: $uname, level: $level, '
      'isLogin: $isLogin, isVip: $isVip)';
}

/// 扫码登录二维码会话。
class BiliQrCodeSession {
  const BiliQrCodeSession({
    required this.url,
    required this.qrcodeKey,
    required this.createdAt,
  });

  /// 用于绘制二维码的登录链接。
  final String url;

  /// 轮询密钥（敏感字段，不输出到日志）。
  final String qrcodeKey;

  final DateTime createdAt;

  @override
  String toString() =>
      'BiliQrCodeSession(hasUrl: ${url.isNotEmpty}, keyLen: ${qrcodeKey.length})';
}

/// B 站扫码登录状态机四态 + 异常态。
enum BiliQrLoginStatus {
  /// 86101：等待扫码。
  waiting,

  /// 86090：已扫码待手机确认。
  scanned,

  /// 0：登录成功。
  confirmed,

  /// 86038：二维码已过期。
  expired,

  /// 其他错误状态。
  failed,
}

/// 扫码轮询结果。
class BiliQrPollResult {
  const BiliQrPollResult({
    required this.status,
    required this.code,
    required this.message,
    this.userInfo,
    this.credentials,
  });

  final BiliQrLoginStatus status;
  final int code;
  final String message;
  final BiliUserInfo? userInfo;
  final BiliCredentials? credentials;

  @override
  String toString() =>
      'BiliQrPollResult(status: ${status.name}, code: $code, '
      'message: $message, loggedIn: ${credentials?.isLoggedIn ?? false})';
}

/// 启动时登录态校验结果。
class BiliLoginValidationResult {
  const BiliLoginValidationResult({
    required this.isLoggedIn,
    required this.expired,
    this.userInfo,
    this.message = '',
  });

  final bool isLoggedIn;

  /// 为 true 表示本地原有登录态已失效并已自动清理退回游客态。
  final bool expired;
  final BiliUserInfo? userInfo;
  final String message;
}

// ============================================================================
// 视频与播放流模型
// ============================================================================

class BiliOwner {
  const BiliOwner({
    required this.mid,
    required this.name,
    this.face = '',
  });

  final int mid;
  final String name;
  final String face;

  factory BiliOwner.fromJson(Map<String, dynamic> json) {
    return BiliOwner(
      mid: _asInt(json['mid']),
      name: _asString(json['name']),
      face: normalizeBiliImageUrl(_asString(json['face'])),
    );
  }
}

class BiliVideoStat {
  const BiliVideoStat({
    this.view = 0,
    this.danmaku = 0,
    this.reply = 0,
    this.favorite = 0,
    this.coin = 0,
    this.share = 0,
    this.like = 0,
  });

  final int view;
  final int danmaku;
  final int reply;
  final int favorite;
  final int coin;
  final int share;
  final int like;

  factory BiliVideoStat.fromJson(Map<String, dynamic> json) {
    return BiliVideoStat(
      view: _asInt(json['view'], _asInt(json['play'])),
      danmaku: _asInt(json['danmaku'], _asInt(json['video_review'])),
      reply: _asInt(json['reply'], _asInt(json['review'])),
      favorite: _asInt(json['favorite'], _asInt(json['favorites'])),
      coin: _asInt(json['coin']),
      share: _asInt(json['share']),
      like: _asInt(json['like']),
    );
  }
}

/// 视频分 P 信息。
class BiliVideoPage {
  const BiliVideoPage({
    required this.cid,
    required this.page,
    required this.part,
    required this.duration,
    this.width = 0,
    this.height = 0,
  });

  final int cid;
  final int page;
  final String part;
  final int duration;
  final int width;
  final int height;

  factory BiliVideoPage.fromJson(Map<String, dynamic> json) {
    final dimension = _asMap(json['dimension']);
    return BiliVideoPage(
      cid: _asInt(json['cid']),
      page: _asInt(json['page'], 1),
      part: _asString(json['part']),
      duration: parseBiliDurationSeconds(json['duration']),
      width: _asInt(dimension['width']),
      height: _asInt(dimension['height']),
    );
  }
}

/// 视频卡片摘要（适用于首页推荐、热门、搜索视频、相关推荐）。
class BiliVideoSummary {
  const BiliVideoSummary({
    required this.aid,
    required this.bvid,
    required this.title,
    required this.cover,
    required this.duration,
    required this.pubdate,
    required this.owner,
    required this.stat,
    this.cid = 0,
    this.desc = '',
    this.rcmdReason = '',
  });

  final int aid;
  final String bvid;
  final int cid;
  final String title;
  final String cover;
  final int duration;
  final int pubdate;
  final BiliOwner owner;
  final BiliVideoStat stat;
  final String desc;
  final String rcmdReason;

  factory BiliVideoSummary.fromRcmdJson(Map<String, dynamic> json) {
    final ownerMap = _asMap(json['owner']);
    final statMap = _asMap(json['stat']);
    final rcmdReasonMap = _asMap(json['rcmd_reason']);
    return BiliVideoSummary(
      aid: _asInt(json['id'], _asInt(json['aid'])),
      bvid: _asString(json['bvid']),
      cid: _asInt(json['cid']),
      title: stripBiliHtmlTags(_asString(json['title'])),
      cover: normalizeBiliImageUrl(_asString(json['pic'])),
      duration: parseBiliDurationSeconds(json['duration']),
      pubdate: _asInt(json['pubdate']),
      owner: BiliOwner.fromJson(ownerMap),
      stat: BiliVideoStat.fromJson(statMap),
      desc: _asString(json['desc']),
      rcmdReason: _asString(rcmdReasonMap['content']),
    );
  }

  factory BiliVideoSummary.fromSearchVideoJson(Map<String, dynamic> json) {
    return BiliVideoSummary(
      aid: _asInt(json['aid'], _asInt(json['id'])),
      bvid: _asString(json['bvid']),
      cid: _asInt(json['cid']),
      title: stripBiliHtmlTags(_asString(json['title'])),
      cover: normalizeBiliImageUrl(_asString(json['pic'])),
      duration: parseBiliDurationSeconds(json['duration']),
      pubdate: _asInt(json['pubdate']),
      owner: BiliOwner(
        mid: _asInt(json['mid']),
        name: _asString(json['author']),
        face: normalizeBiliImageUrl(_asString(json['upic'])),
      ),
      stat: BiliVideoStat(
        view: _asInt(json['play']),
        danmaku: _asInt(json['video_review'], _asInt(json['danmaku'])),
        reply: _asInt(json['review']),
        favorite: _asInt(json['favorites']),
        like: _asInt(json['like']),
      ),
      desc: _asString(json['description']),
    );
  }
}

typedef BiliHistoryCursor = ({int max, int viewAt, String business});

class BiliHistoryEntry {
  BiliHistoryEntry.fromJson(Map<String, dynamic> json) {
    final history = _asMap(json['history']);
    business = _asString(history['business']);
    final oid = _asInt(history['oid']);
    final kid = _asInt(json['kid'], oid);
    deletionKey = '${business}_$kid';
    episodeId = _asInt(history['epid']);
    seasonId = business == 'pgc' ? _asInt(history['oid'], kid) : 0;
    viewedAt = DateTime.fromMillisecondsSinceEpoch(_asInt(json['view_at']) * 1000);
    progress = _asInt(json['progress']);
    video = BiliVideoSummary.fromRcmdJson({
      'aid': oid,
      'bvid': history['bvid'],
      'cid': history['cid'],
      'title': json['title'],
      'pic': json['cover'],
      'duration': json['duration'],
      'owner': {'name': json['author_name']},
    });
  }

  late final String business;
  late final String deletionKey;
  late final int episodeId;
  late final int seasonId;
  late final DateTime viewedAt;
  late final int progress;
  late final BiliVideoSummary video;

  bool get isVideo => business == 'archive' || business == 'pgc';
}

class BiliDynamicEntry {
  BiliDynamicEntry.fromJson(Map<String, dynamic> json, {bool includeOriginal = true}) {
    final modules = _asMap(json['modules']);
    final author = _asMap(modules['module_author']);
    final content = _asMap(modules['module_dynamic']);
    final major = _asMap(content['major']);
    final opus = _asMap(major['opus']);
    final archive = _asMap(major['archive']);
    final ugcSeason = _asMap(major['ugc_season']);
    final attachedVideo = _asMap(_asMap(content['additional'])['ugc']);
    final videoCard = archive.isNotEmpty
        ? archive
        : ugcSeason.isNotEmpty
            ? ugcSeason
            : attachedVideo;

    id = _asString(json['id_str'], _asString(json['id']));
    mid = _asInt(author['mid']);
    name = _asString(author['name']);
    avatar = normalizeBiliImageUrl(_asString(author['face']));
    publishedAt = _asInt(author['pub_ts']);
    publishedLabel = _asString(author['pub_time']);
    title = _asString(opus['title']);
    final description = _asString(_asMap(content['desc'])['text']);
    body = description.isNotEmpty
        ? description
        : _asString(_asMap(opus['summary'])['text'], _asString(videoCard['desc']));

    // 图片动态同时兼容旧版 draw 和新版 opus。
    final pictures = opus.isEmpty
        ? _asList(_asMap(major['draw'])['items'])
        : _asList(opus['pics']);
    images = List.unmodifiable(pictures.map((raw) {
      final image = _asMap(raw);
      return normalizeBiliImageUrl(_asString(image['url'], _asString(image['src'])));
    }).where((url) => url.isNotEmpty));

    video = videoCard.isEmpty
        ? null
        : BiliVideoSummary.fromRcmdJson({
          'aid': videoCard['aid'] ?? videoCard['id_str'],
        'bvid': videoCard['bvid'],
        'title': videoCard['title'],
        'pic': videoCard['cover'],
          'duration': videoCard['duration_text'] ?? videoCard['duration'],
      });
    isForward = json['type'] == 'DYNAMIC_TYPE_FORWARD' || json['orig'] is Map;
    final orig = _asMap(json['orig']);
    original = includeOriginal && orig.isNotEmpty && orig['type'] != 'DYNAMIC_TYPE_NONE'
        ? BiliDynamicEntry.fromJson(orig, includeOriginal: false)
        : null;
  }

  late final String id;
  late final int mid;
  late final String name;
  late final String avatar;
  late final int publishedAt;
  late final String publishedLabel;
  late final String title;
  late final String body;
  late final List<String> images;
  late final bool isForward;
  late final BiliVideoSummary? video;
  late final BiliDynamicEntry? original;
}

/// 视频详情（来自 `/x/web-interface/view`）。
class BiliVideoDetail {
  const BiliVideoDetail({
    required this.aid,
    required this.bvid,
    required this.cid,
    required this.title,
    required this.desc,
    required this.cover,
    required this.duration,
    required this.pubdate,
    required this.owner,
    required this.stat,
    required this.pages,
    this.tname = '',
    this.redirectUrl = '',
  });

  final int aid;
  final String bvid;
  final int cid;
  final String title;
  final String desc;
  final String cover;
  final int duration;
  final int pubdate;
  final String tname;
  final BiliOwner owner;
  final BiliVideoStat stat;
  final List<BiliVideoPage> pages;
  final String redirectUrl;

  /// 部分番剧稿件在 view 接口会返回指向 bangumi 的 `redirect_url`。
  bool get isBangumiRedirect => redirectUrl.contains('/bangumi/play/');

  factory BiliVideoDetail.fromViewJson(Map<String, dynamic> json) {
    final pagesJson = _asList(json['pages']);
    final pages = [
      for (final item in pagesJson) BiliVideoPage.fromJson(_asMap(item)),
    ];
    return BiliVideoDetail(
      aid: _asInt(json['aid']),
      bvid: _asString(json['bvid']),
      cid: _asInt(json['cid'], pages.isNotEmpty ? pages.first.cid : 0),
      title: _asString(json['title']),
      desc: _asString(json['desc']),
      cover: normalizeBiliImageUrl(_asString(json['pic'])),
      duration: parseBiliDurationSeconds(json['duration']),
      pubdate: _asInt(json['pubdate']),
      tname: _asString(json['tname']),
      owner: BiliOwner.fromJson(_asMap(json['owner'])),
      stat: BiliVideoStat.fromJson(_asMap(json['stat'])),
      pages: pages,
      redirectUrl: _asString(json['redirect_url']),
    );
  }
}

/// B 站清晰度档位与账号权限要求。
class BiliQualityOption {
  const BiliQualityOption({
    required this.qn,
    required this.description,
    required this.requiresLogin,
    required this.requiresVip,
  });

  static const int qn360p = 16;
  static const int qn480p = 32;
  static const int qn720p = 64;
  static const int qn1080p = 80;
  static const int qn1080pPlus = 112;
  static const int qn1080p60 = 116;
  static const int qn4k = 120;
  static const int qnHdr = 125;
  static const int qnDolby = 126;
  static const int qn8k = 127;

  /// 未登录游客允许的最高清晰度（480P）。
  static const int guestMaxQn = qn480p;

  /// 普通登录用户允许的最高清晰度（1080P）。
  static const int loggedInMaxQn = qn1080p;

  final int qn;
  final String description;
  final bool requiresLogin;
  final bool requiresVip;

  /// 按清晰度档位解析标准描述与权限要求。
  static BiliQualityOption forQn(int qn, {String? description}) {
    final fallbackDesc = switch (qn) {
      qn360p => '360P 流畅',
      qn480p => '480P 清晰',
      qn720p => '720P 高清',
      qn1080p => '1080P 高清',
      qn1080pPlus => '1080P+ 高码率',
      qn1080p60 => '1080P 60帧',
      qn4k => '4K 超清',
      qnHdr => 'HDR 真彩色',
      qnDolby => '杜比视界',
      qn8k => '8K 超高清',
      _ => '${qn}P',
    };
    final requiresVip = qn >= qn1080pPlus;
    final requiresLogin = qn > guestMaxQn;
    return BiliQualityOption(
      qn: qn,
      description: (description != null && description.trim().isNotEmpty)
          ? description.trim()
          : fallbackDesc,
      requiresLogin: requiresLogin,
      requiresVip: requiresVip,
    );
  }

  /// 当前账号状态是否可选该清晰度。
  bool isAvailableFor({required bool isLoggedIn, required bool isVip}) {
    if (requiresVip) {
      return isLoggedIn && isVip;
    }
    if (requiresLogin) {
      return isLoggedIn;
    }
    return true;
  }

  /// 清晰度选择器标签文案（无限制时返回 null）。
  String? get requirementLabel {
    if (requiresVip) return '需要大会员';
    if (requiresLogin) return '需要登录';
    return null;
  }

  /// 用户点击不可用清晰度时的具体提示原因；可用时返回 null。
  String? unavailableReason({required bool isLoggedIn, required bool isVip}) {
    if (isAvailableFor(isLoggedIn: isLoggedIn, isVip: isVip)) {
      return null;
    }
    if (!isLoggedIn) {
      if (requiresVip) {
        return '该清晰度（$description）需要登录大会员账号，请先扫码登录';
      }
      return '未登录最高仅支持 480P，登录 B 站账号后可解锁 $description';
    }
    if (requiresVip && !isVip) {
      return '该清晰度（$description）需要 B 站大会员';
    }
    return '当前账号暂不支持 $description';
  }
}

/// DASH 单条视频流或音频流。
///
/// 线路优选规则（将 PCDN/MCDN 降权到官方 UPOS 之后）参考 PiliPala / BiliSail（GPL-3.0）。
class BiliDashStream {
  const BiliDashStream({
    required this.id,
    required this.baseUrl,
    this.backupUrls = const <String>[],
    this.bandwidth = 0,
    this.mimeType = '',
    this.codecs = '',
    this.width = 0,
    this.height = 0,
    this.frameRate = '',
    this.codecid = 0,
  });

  final int id;
  final String baseUrl;
  final List<String> backupUrls;
  final int bandwidth;
  final String mimeType;
  final String codecs;
  final int width;
  final int height;
  final String frameRate;

  /// 视频编码 ID：7=AVC(H.264), 12=HEVC(H.265), 13=AV1。
  final int codecid;

  /// B 站 DASH 标准音轨 ID（AAC 立体声）。
  static const int audioId64k = 30216;
  static const int audioId132k = 30232;
  static const int audioId192k = 30280;

  /// B 站特殊高规音轨 ID（杜比全景声 / Hi-Res FLAC，默认跳过避免声道错位或音量异常）。
  static const int audioIdDolby = 30250;
  static const int audioIdHiResFlac = 30251;
  static const int audioIdDolbySpatial = 30255;

  /// 标准 AAC 音轨默认优先级：192k(30280) > 132k(30232) > 64k(30216)。
  static const List<int> standardAudioPriority = <int>[
    audioId192k,
    audioId132k,
    audioId64k,
  ];

  /// 是否为杜比（Dolby Atmos / E-AC-3 / AC-3）音轨。
  bool get isDolbyAudio {
    if (id == audioIdDolby || id == audioIdDolbySpatial) {
      return true;
    }
    final lowerCodec = codecs.toLowerCase();
    final lowerMime = mimeType.toLowerCase();
    return lowerCodec.contains('ec-3') ||
        lowerCodec.contains('ac-3') ||
        lowerCodec.contains('eac3') ||
        lowerCodec.contains('ac3') ||
        lowerMime.contains('ec-3') ||
        lowerMime.contains('dolby');
  }

  /// 是否为 Hi-Res FLAC 无损音轨。
  bool get isFlacAudio {
    if (id == audioIdHiResFlac) {
      return true;
    }
    final lowerCodec = codecs.toLowerCase();
    final lowerMime = mimeType.toLowerCase();
    return lowerCodec.contains('flac') || lowerMime.contains('flac');
  }

  /// 是否为标准 AAC（立体声兼容）音轨。
  bool get isStandardAacAudio {
    if (isDolbyAudio || isFlacAudio) {
      return false;
    }
    if (standardAudioPriority.contains(id)) {
      return true;
    }
    final lowerCodec = codecs.toLowerCase();
    return lowerCodec.isEmpty ||
        lowerCodec.contains('mp4a') ||
        lowerCodec.contains('aac');
  }

  /// 全部候选 URL（去重，优先官方 UPOS/CDN，将 PCDN/MCDN/第三方边缘节点降权到末尾）。
  List<String> get preferredUrls {
    final seen = <String>{};
    final ordered = <String>[];
    for (final candidate in <String>[baseUrl, ...backupUrls]) {
      final trimmed = candidate.trim();
      if (trimmed.isNotEmpty && seen.add(trimmed)) {
        ordered.add(trimmed);
      }
    }
    final upos = <String>[];
    final standard = <String>[];
    final pcdn = <String>[];
    for (final url in ordered) {
      if (_isPcdnOrMcdnUrl(url)) {
        pcdn.add(url);
      } else if (_isOfficialUposUrl(url)) {
        upos.add(url);
      } else {
        standard.add(url);
      }
    }
    return <String>[...upos, ...standard, ...pcdn];
  }

  String get preferredUrl {
    final urls = preferredUrls;
    return urls.isEmpty ? '' : urls.first;
  }

  static bool _isOfficialUposUrl(String url) {
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    return host.contains('upos-') && host.endsWith('.bilivideo.com');
  }

  static bool _isPcdnOrMcdnUrl(String url) {
    final lower = url.toLowerCase();
    return lower.contains('mcdn.bilivideo.') ||
        lower.contains('.szbdyd.com') ||
        lower.contains('pcdn.bilivideo.') ||
        lower.contains('.edge.') ||
        lower.contains('mountaintoys.cn');
  }

  factory BiliDashStream.fromJson(Map<String, dynamic> json) {
    final rawBase = _asString(json['baseUrl'], _asString(json['base_url']));
    final rawBackups = _asList(json['backupUrl'] ?? json['backup_url']);
    return BiliDashStream(
      id: _asInt(json['id']),
      baseUrl: rawBase,
      backupUrls: [
        for (final item in rawBackups)
          if (_asString(item).trim().isNotEmpty) _asString(item).trim(),
      ],
      bandwidth: _asInt(json['bandwidth']),
      mimeType: _asString(json['mimeType'], _asString(json['mime_type'])),
      codecs: _asString(json['codecs']),
      width: _asInt(json['width']),
      height: _asInt(json['height']),
      frameRate: _asString(json['frameRate'], _asString(json['frame_rate'])),
      codecid: _asInt(json['codecid']),
    );
  }
}

/// DURL 传统合并流分段（兼容旧视频或降级播放）。
class BiliDurlSegment {
  const BiliDurlSegment({
    required this.order,
    required this.lengthMs,
    required this.sizeBytes,
    required this.url,
    this.backupUrls = const <String>[],
  });

  final int order;
  final int lengthMs;
  final int sizeBytes;
  final String url;
  final List<String> backupUrls;

  factory BiliDurlSegment.fromJson(Map<String, dynamic> json) {
    final rawBackups = _asList(json['backup_url']);
    return BiliDurlSegment(
      order: _asInt(json['order'], 1),
      lengthMs: _asInt(json['length']),
      sizeBytes: _asInt(json['size']),
      url: _asString(json['url']),
      backupUrls: [
        for (final item in rawBackups)
          if (_asString(item).trim().isNotEmpty) _asString(item).trim(),
      ],
    );
  }
}

/// 供 `media_kit` / libmpv 使用的 DASH 音视频分离源封装。
///
/// 第 3 批播放器接入方式：
/// - 主媒体轨打开 `videoUrl` 并附带 `httpHeaders`（含 `Referer: https://www.bilibili.com/`）
/// - 当 `audioUrl` 非空时，通过 `AudioTrack.uri(audioUrl)` 或 mpv `audio-file` 外挂音轨合并播放
class BiliDashMediaSource {
  const BiliDashMediaSource({
    required this.video,
    this.audio,
    required this.headers,
  });

  final BiliDashStream video;
  final BiliDashStream? audio;
  final Map<String, String> headers;

  String get videoUrl => video.preferredUrl;
  String? get audioUrl {
    final url = audio?.preferredUrl ?? '';
    return url.isEmpty ? null : url;
  }

  /// 生成供播放层直接消费的配置描述。
  Map<String, dynamic> toMediaKitDescriptor() {
    return <String, dynamic>{
      'videoUrl': videoUrl,
      'audioUrl': audioUrl,
      'videoQuality': video.id,
      'videoCodecid': video.codecid,
      'audioId': audio?.id,
      'audioCodecs': audio?.codecs,
      'audioBandwidth': audio?.bandwidth,
      'httpHeaders': Map<String, String>.unmodifiable(headers),
    };
  }
}

/// `playurl` 解析结果（同时支持 DASH 音视频分离与 DURL 回退）。
class BiliPlayUrlResult {
  const BiliPlayUrlResult({
    required this.quality,
    required this.format,
    required this.timelengthMs,
    required this.acceptQuality,
    required this.acceptDescription,
    required this.qualityOptions,
    required this.videoStreams,
    required this.audioStreams,
    required this.durlSegments,
    required this.headers,
    this.requestedQuality,
    this.isGuestDegraded = false,
    this.degradeReason,
  });

  final int quality;
  final String format;
  final int timelengthMs;
  final List<int> acceptQuality;
  final List<String> acceptDescription;
  final List<BiliQualityOption> qualityOptions;
  final List<BiliDashStream> videoStreams;
  final List<BiliDashStream> audioStreams;
  final List<BiliDurlSegment> durlSegments;
  final Map<String, String> headers;
  final int? requestedQuality;

  /// 未登录或权限不足导致实际清晰度低于请求值时为 true。
  final bool isGuestDegraded;

  /// 清晰度受限或降级时的明确原因文案。
  final String? degradeReason;

  bool get isDash => videoStreams.isNotEmpty;
  bool get hasPlayableStream =>
      videoStreams.isNotEmpty || durlSegments.isNotEmpty;

  /// 按兼容性与清晰度优先级挑选最佳 DASH 音轨。
  ///
  /// 默认跳过杜比全景声（30250）与 Hi-Res FLAC（30251），避免在非专门解码链上出现音量偏小或声道错位：
  /// 1. 优先标准 AAC：`30280(192k) > 30232(132k) > 30216(64k)`；
  /// 2. 其次其他非杜比/非 FLAC 音轨（按 bandwidth 降序）；
  /// 3. 仅当全部可用音轨都为杜比/FLAC（无任何 AAC）时，最后兜底（优先 FLAC 再杜比），避免彻底无声。
  /// 若显式传入 [allowFlac] / [allowDolby] 为 true，则允许对应高规音轨参与优先选择。
  BiliDashStream? selectBestAudioStream({
    bool allowDolby = false,
    bool allowFlac = false,
  }) {
    if (audioStreams.isEmpty) {
      return null;
    }

    int audioRank(BiliDashStream stream) {
      final isFlac = stream.isFlacAudio;
      final isDolby = stream.isDolbyAudio;

      if (isFlac) {
        return allowFlac ? 0 : 100;
      }
      if (isDolby) {
        return allowDolby ? 1 : 101;
      }

      final standardIdx = BiliDashStream.standardAudioPriority.indexOf(
        stream.id,
      );
      if (standardIdx >= 0) {
        // 标准 AAC 固定排在 10 / 11 / 12（30280 > 30232 > 30216）。
        return 10 + standardIdx;
      }
      if (stream.isStandardAacAudio) {
        return 20;
      }
      return 30;
    }

    final sortedAudio = List<BiliDashStream>.from(audioStreams)
      ..sort((a, b) {
        // 先保证可播地址优先，避免空的 30280 条目遮蔽可播的 30232/30216 导致静音。
        final aHasUrl = a.preferredUrl.isNotEmpty ? 0 : 1;
        final bHasUrl = b.preferredUrl.isNotEmpty ? 0 : 1;
        if (aHasUrl != bHasUrl) return aHasUrl.compareTo(bHasUrl);
        final rankCmp = audioRank(a).compareTo(audioRank(b));
        if (rankCmp != 0) return rankCmp;
        return b.bandwidth.compareTo(a.bandwidth);
      });
    final best = sortedAudio.first;
    return best.preferredUrl.isEmpty ? null : best;
  }

  /// 从 DASH 流列表中挑选最佳视频轨与兼容标准音频轨。
  ///
  /// [codecPriority] 默认优先 AVC(7) → HEVC(12) → AV1(13)，以保证硬件解码兼容性。
  /// 音频轨默认优先 `30280 > 30232 > 30216`，跳过杜比（30250）与 FLAC（30251）。
  BiliDashMediaSource? selectDashMedia({
    int? preferredQn,
    List<int> codecPriority = const <int>[7, 12, 13],
    bool allowDolby = false,
    bool allowFlac = false,
  }) {
    if (videoStreams.isEmpty) {
      return null;
    }
    final targetQn = preferredQn ?? quality;
    var candidates = videoStreams.where((s) => s.id == targetQn).toList();
    if (candidates.isEmpty) {
      // 目标档位缺失时，优先取不超过 targetQn 的最高档；若全部流都高于目标档位，则取最低可用档位以遵守清晰度上限。
      final lowerOrEqual = videoStreams.where((s) => s.id <= targetQn).toList();
      final int bestQn;
      if (lowerOrEqual.isNotEmpty) {
        bestQn = lowerOrEqual.map((s) => s.id).reduce((a, b) => a > b ? a : b);
        candidates = lowerOrEqual.where((s) => s.id == bestQn).toList();
      } else {
        bestQn = videoStreams.map((s) => s.id).reduce((a, b) => a < b ? a : b);
        candidates = videoStreams.where((s) => s.id == bestQn).toList();
      }
    }

    int codecRank(int codecid) {
      final idx = codecPriority.indexOf(codecid);
      return idx >= 0 ? idx : codecPriority.length;
    }

    candidates.sort((a, b) {
      final codecCmp = codecRank(a.codecid).compareTo(codecRank(b.codecid));
      if (codecCmp != 0) return codecCmp;
      return b.bandwidth.compareTo(a.bandwidth);
    });

    final bestAudio = selectBestAudioStream(
      allowDolby: allowDolby,
      allowFlac: allowFlac,
    );

    return BiliDashMediaSource(
      video: candidates.first,
      audio: bestAudio,
      headers: headers,
    );
  }

  factory BiliPlayUrlResult.fromJson(
    Map<String, dynamic> data, {
    required Map<String, String> headers,
    required bool isLoggedIn,
    required bool isVip,
    int? requestedQuality,
  }) {
    final quality = _asInt(data['quality']);
    final format = _asString(data['format']);
    final timelengthMs = _asInt(data['timelength']);

    final acceptQuality = [
      for (final item in _asList(data['accept_quality'])) _asInt(item),
    ].where((qn) => qn > 0).toList(growable: false);

    final acceptDescription = [
      for (final item in _asList(data['accept_description'])) _asString(item),
    ];

    final qualityOptions = <BiliQualityOption>[];
    for (var i = 0; i < acceptQuality.length; i++) {
      final desc = i < acceptDescription.length ? acceptDescription[i] : null;
      qualityOptions.add(
        BiliQualityOption.forQn(acceptQuality[i], description: desc),
      );
    }

    final dash = _asMap(data['dash']);
    final videoStreams = <BiliDashStream>[
      for (final item in _asList(dash['video']))
        BiliDashStream.fromJson(_asMap(item)),
    ];
    final audioStreams = <BiliDashStream>[
      for (final item in _asList(dash['audio']))
        BiliDashStream.fromJson(_asMap(item)),
    ];
    // 兼容杜比全景声 / Hi-Res 无损音轨作为补充。
    final dolby = _asMap(dash['dolby']);
    for (final item in _asList(dolby['audio'])) {
      audioStreams.add(BiliDashStream.fromJson(_asMap(item)));
    }
    final flac = _asMap(dash['flac']);
    final flacAudio = _asMap(flac['audio']);
    if (flacAudio.isNotEmpty) {
      audioStreams.add(BiliDashStream.fromJson(flacAudio));
    }

    final durlSegments = <BiliDurlSegment>[
      for (final item in _asList(data['durl']))
        BiliDurlSegment.fromJson(_asMap(item)),
    ];

    var isGuestDegraded = false;
    String? degradeReason;
    final desiredQn = requestedQuality;
    if (!isLoggedIn) {
      if ((desiredQn != null && desiredQn > BiliQualityOption.guestMaxQn) ||
          (quality > 0 &&
              quality <= BiliQualityOption.guestMaxQn &&
              acceptQuality.any((qn) => qn > BiliQualityOption.guestMaxQn))) {
        isGuestDegraded = true;
        degradeReason = '未登录最高仅支持 480P，登录 B 站账号后可解锁 1080P';
      }
    } else if (!isVip &&
        desiredQn != null &&
        desiredQn >= BiliQualityOption.qn1080pPlus &&
        quality < desiredQn) {
      isGuestDegraded = true;
      degradeReason =
          BiliQualityOption.forQn(desiredQn).unavailableReason(
            isLoggedIn: isLoggedIn,
            isVip: isVip,
          ) ??
          '该清晰度需要 B 站大会员';
    }

    return BiliPlayUrlResult(
      quality: quality,
      format: format,
      timelengthMs: timelengthMs,
      acceptQuality: acceptQuality,
      acceptDescription: acceptDescription,
      qualityOptions: qualityOptions,
      videoStreams: videoStreams,
      audioStreams: audioStreams,
      durlSegments: durlSegments,
      headers: Map<String, String>.unmodifiable(headers),
      requestedQuality: requestedQuality,
      isGuestDegraded: isGuestDegraded,
      degradeReason: degradeReason,
    );
  }
}

// ============================================================================
// 搜索结果模型（番剧 / 用户 / 直播间 / 分页包装）
// ============================================================================

enum BiliSearchType {
  video('video'),
  mediaBangumi('media_bangumi'),
  biliUser('bili_user'),
  liveRoom('live_room');

  const BiliSearchType(this.apiValue);
  final String apiValue;
}

class BiliSearchPage<T> {
  const BiliSearchPage({
    required this.items,
    required this.page,
    required this.pageSize,
    required this.numResults,
    required this.numPages,
  });

  final List<T> items;
  final int page;
  final int pageSize;
  final int numResults;
  final int numPages;

  bool get hasMore => page < numPages && items.isNotEmpty;
}

class BiliBangumiSummary {
  const BiliBangumiSummary({
    required this.seasonId,
    required this.mediaId,
    required this.title,
    required this.cover,
    this.areas = '',
    this.styles = '',
    this.score = 0,
    this.indexShow = '',
    this.epSize = 0,
    this.badges = const <String>[],
  });

  final int seasonId;
  final int mediaId;
  final String title;
  final String cover;
  final String areas;
  final String styles;
  final double score;
  final String indexShow;
  final int epSize;
  final List<String> badges;

  factory BiliBangumiSummary.fromSearchJson(Map<String, dynamic> json) {
    final mediaScore = _asMap(json['media_score']);
    final badgesList = <String>[];
    for (final b in _asList(json['badges'])) {
      final text = _asString(_asMap(b)['text']).trim();
      if (text.isNotEmpty) {
        badgesList.add(text);
      }
    }
    return BiliBangumiSummary(
      seasonId: _asInt(json['season_id']),
      mediaId: _asInt(json['media_id']),
      title: stripBiliHtmlTags(_asString(json['title'])),
      cover: normalizeBiliImageUrl(_asString(json['cover'])),
      areas: _asString(json['areas']),
      styles: _asString(json['styles']),
      score: _asDouble(mediaScore['score']),
      indexShow: _asString(json['index_show']),
      epSize: _asInt(json['ep_size']),
      badges: badgesList,
    );
  }
}

/// 番剧单集信息（来自 `/pgc/view/web/season`）。
class BiliBangumiEpisode {
  const BiliBangumiEpisode({
    required this.epId,
    required this.cid,
    required this.aid,
    required this.bvid,
    required this.title,
    this.longTitle = '',
    this.cover = '',
    this.badge = '',
    this.duration = 0,
  });

  final int epId;
  final int cid;
  final int aid;
  final String bvid;
  final String title;
  final String longTitle;
  final String cover;
  final String badge;
  final int duration;

  String get displayTitle =>
      longTitle.isNotEmpty ? '$title $longTitle' : title;

  factory BiliBangumiEpisode.fromJson(Map<String, dynamic> json) {
    return BiliBangumiEpisode(
      epId: _asInt(json['id'], _asInt(json['ep_id'])),
      cid: _asInt(json['cid']),
      aid: _asInt(json['aid']),
      bvid: _asString(json['bvid']),
      title: _asString(json['title'], _asString(json['show_title'])),
      longTitle: _asString(json['long_title']),
      cover: normalizeBiliImageUrl(_asString(json['cover'])),
      badge: _asString(json['badge']),
      duration: parseBiliDurationSeconds(json['duration']) ~/
          (parseBiliDurationSeconds(json['duration']) > 86400 ? 1000 : 1),
    );
  }
}

/// 番剧剧集详情（来自 `/pgc/view/web/season`）。
class BiliBangumiSeasonDetail {
  const BiliBangumiSeasonDetail({
    required this.seasonId,
    required this.title,
    required this.cover,
    required this.evaluate,
    required this.episodes,
    this.subtitle = '',
  });

  final int seasonId;
  final String title;
  final String cover;
  final String evaluate;
  final String subtitle;
  final List<BiliBangumiEpisode> episodes;

  factory BiliBangumiSeasonDetail.fromSeasonJson(Map<String, dynamic> json) {
    final epList = _asList(json['episodes']);
    return BiliBangumiSeasonDetail(
      seasonId: _asInt(json['season_id']),
      title: _asString(json['title'], _asString(json['season_title'])),
      cover: normalizeBiliImageUrl(_asString(json['cover'])),
      evaluate: _asString(json['evaluate']),
      subtitle: _asString(json['subtitle']),
      episodes: [
        for (final item in epList) BiliBangumiEpisode.fromJson(_asMap(item)),
      ],
    );
  }
}

class BiliUserSearchItem {
  const BiliUserSearchItem({
    required this.mid,
    required this.uname,
    required this.face,
    this.usign = '',
    this.fans = 0,
    this.videos = 0,
    this.level = 0,
    this.isLive = false,
    this.roomId = 0,
  });

  final int mid;
  final String uname;
  final String face;
  final String usign;
  final int fans;
  final int videos;
  final int level;
  final bool isLive;
  final int roomId;

  factory BiliUserSearchItem.fromSearchJson(Map<String, dynamic> json) {
    return BiliUserSearchItem(
      mid: _asInt(json['mid']),
      uname: stripBiliHtmlTags(_asString(json['uname'])),
      face: normalizeBiliImageUrl(_asString(json['upic'])),
      usign: _asString(json['usign']),
      fans: _asInt(json['fans']),
      videos: _asInt(json['videos']),
      level: _asInt(json['level']),
      isLive: _asInt(json['is_live']) == 1,
      roomId: _asInt(json['room_id']),
    );
  }
}

// ============================================================================
// 直播模型
// ============================================================================

class BiliLiveArea {
  const BiliLiveArea({
    required this.id,
    required this.parentId,
    required this.name,
    this.parentName = '',
    this.pic = '',
  });

  final int id;
  final int parentId;
  final String name;
  final String parentName;
  final String pic;

  factory BiliLiveArea.fromJson(
    Map<String, dynamic> json, {
    int? fallbackParentId,
    String? fallbackParentName,
  }) {
    return BiliLiveArea(
      id: _asInt(json['id']),
      parentId: _asInt(json['parent_id'], fallbackParentId ?? 0),
      name: _asString(json['name']),
      parentName: _asString(json['parent_name'], fallbackParentName ?? ''),
      pic: normalizeBiliImageUrl(_asString(json['pic'])),
    );
  }
}

class BiliLiveRoom {
  const BiliLiveRoom({
    required this.roomId,
    required this.uid,
    required this.uname,
    required this.title,
    required this.cover,
    this.face = '',
    this.areaName = '',
    this.parentAreaName = '',
    this.online = 0,
    this.liveStatus = 1,
  });

  final int roomId;
  final int uid;
  final String uname;
  final String title;
  final String cover;
  final String face;
  final String areaName;
  final String parentAreaName;
  final int online;

  /// 直播状态：0=未开播，1=直播中，2=轮播中。
  final int liveStatus;

  bool get isLive => liveStatus == 1;

  factory BiliLiveRoom.fromListJson(Map<String, dynamic> json) {
    final coverRaw = _asString(
      json['cover'],
      _asString(json['user_cover'], _asString(json['system_cover'])),
    );
    return BiliLiveRoom(
      roomId: _asInt(json['roomid'], _asInt(json['room_id'])),
      uid: _asInt(json['uid']),
      uname: stripBiliHtmlTags(_asString(json['uname'])),
      title: stripBiliHtmlTags(_asString(json['title'])),
      cover: normalizeBiliImageUrl(coverRaw),
      face: normalizeBiliImageUrl(
        _asString(json['face'], _asString(json['uface'])),
      ),
      areaName: _asString(json['area_name'], _asString(json['cate_name'])),
      parentAreaName: _asString(json['parent_name']),
      online: _asInt(json['online']),
      liveStatus: _asInt(json['live_status'], 1),
    );
  }
}

class BiliLiveStream {
  const BiliLiveStream({
    required this.protocolName,
    required this.formatName,
    required this.codecName,
    required this.qn,
    required this.url,
    this.backupUrls = const <String>[],
  });

  /// `http_stream` 或 `http_hls`。
  final String protocolName;

  /// `flv`、`ts` 或 `fmp4`。
  final String formatName;

  /// `avc` 或 `hevc`。
  final String codecName;
  final int qn;
  final String url;
  final List<String> backupUrls;

  List<String> get allUrls => <String>[url, ...backupUrls];
}

class BiliLivePlayInfo {
  const BiliLivePlayInfo({
    required this.roomId,
    required this.uid,
    required this.liveStatus,
    required this.currentQn,
    required this.acceptQn,
    required this.qnDescriptions,
    required this.streams,
    required this.headers,
  });

  final int roomId;
  final int uid;
  final int liveStatus;
  final int currentQn;
  final List<int> acceptQn;
  final Map<int, String> qnDescriptions;
  final List<BiliLiveStream> streams;
  final Map<String, String> headers;

  bool get isLive => liveStatus == 1;

  /// 按兼容性优先挑选直播流（优先 HLS fmp4/ts，其次 HTTP-FLV；同协议优先 AVC）。
  BiliLiveStream? selectPreferredStream({bool preferHls = true}) {
    if (streams.isEmpty) {
      return null;
    }
    int score(BiliLiveStream s) {
      var pts = 0;
      if (preferHls && s.protocolName == 'http_hls') pts += 100;
      if (!preferHls && s.protocolName == 'http_stream') pts += 100;
      if (s.formatName == 'fmp4') pts += 20;
      if (s.formatName == 'ts') pts += 15;
      if (s.formatName == 'flv') pts += 10;
      if (s.codecName == 'avc') pts += 5;
      return pts;
    }

    final sorted = List<BiliLiveStream>.from(streams)
      ..sort((a, b) => score(b).compareTo(score(a)));
    return sorted.first;
  }

  factory BiliLivePlayInfo.fromPlayInfoJson(
    Map<String, dynamic> data, {
    required Map<String, String> headers,
  }) {
    final playurlInfo = _asMap(data['playurl_info']);
    final playurl = _asMap(playurlInfo['playurl']);
    final gQnDesc = _asList(playurl['g_qn_desc']);
    final qnDescriptions = <int, String>{};
    for (final item in gQnDesc) {
      final map = _asMap(item);
      final qn = _asInt(map['qn']);
      final desc = _asString(map['desc']);
      if (qn > 0 && desc.isNotEmpty) {
        qnDescriptions[qn] = desc;
      }
    }

    var currentQn = 0;
    final acceptQnSet = <int>{};
    final streams = <BiliLiveStream>[];

    for (final streamObj in _asList(playurl['stream'])) {
      final streamMap = _asMap(streamObj);
      final protocolName = _asString(streamMap['protocol_name']);
      for (final formatObj in _asList(streamMap['format'])) {
        final formatMap = _asMap(formatObj);
        final formatName = _asString(formatMap['format_name']);
        for (final codecObj in _asList(formatMap['codec'])) {
          final codecMap = _asMap(codecObj);
          final codecName = _asString(codecMap['codec_name']);
          final qn = _asInt(codecMap['current_qn']);
          if (currentQn == 0 && qn > 0) {
            currentQn = qn;
          }
          for (final aqn in _asList(codecMap['accept_qn'])) {
            final parsed = _asInt(aqn);
            if (parsed > 0) {
              acceptQnSet.add(parsed);
            }
          }
          final baseUrl = _asString(codecMap['base_url']);
          final urls = <String>[];
          for (final urlObj in _asList(codecMap['url_info'])) {
            final urlMap = _asMap(urlObj);
            final host = _asString(urlMap['host']);
            final extra = _asString(urlMap['extra']);
            if (host.isNotEmpty && baseUrl.isNotEmpty) {
              urls.add('$host$baseUrl$extra');
            }
          }
          if (urls.isNotEmpty) {
            streams.add(
              BiliLiveStream(
                protocolName: protocolName,
                formatName: formatName,
                codecName: codecName,
                qn: qn,
                url: urls.first,
                backupUrls: urls.length > 1 ? urls.sublist(1) : const [],
              ),
            );
          }
        }
      }
    }

    final acceptQn = acceptQnSet.toList()..sort((a, b) => b.compareTo(a));
    return BiliLivePlayInfo(
      roomId: _asInt(data['room_id']),
      uid: _asInt(data['uid']),
      liveStatus: _asInt(data['live_status']),
      currentQn: currentQn,
      acceptQn: acceptQn,
      qnDescriptions: qnDescriptions,
      streams: streams,
      headers: Map<String, String>.unmodifiable(headers),
    );
  }
}

// ============================================================================
// 评论模型（主评论 + 二级回复 + 游标分页）
// ============================================================================

class BiliCommentMember {
  const BiliCommentMember({
    required this.mid,
    required this.uname,
    required this.avatar,
    this.level = 0,
    this.isVip = false,
    this.vipLabel = '',
  });

  final int mid;
  final String uname;
  final String avatar;
  final int level;
  final bool isVip;
  final String vipLabel;

  factory BiliCommentMember.fromJson(Map<String, dynamic> json) {
    final levelInfo = _asMap(json['level_info']);
    final vip = _asMap(json['vip']);
    final vipLabelMap = _asMap(vip['label']);
    return BiliCommentMember(
      mid: _asInt(json['mid']),
      uname: _asString(json['uname']),
      avatar: normalizeBiliImageUrl(_asString(json['avatar'])),
      level: _asInt(levelInfo['current_level']),
      isVip: _asInt(vip['vipStatus']) == 1 && _asInt(vip['vipType']) > 0,
      vipLabel: _asString(vipLabelMap['text']),
    );
  }
}

class BiliCommentItem {
  const BiliCommentItem({
    required this.rpid,
    required this.oid,
    required this.type,
    required this.root,
    required this.parent,
    required this.ctime,
    required this.like,
    required this.rcount,
    required this.message,
    required this.member,
    this.location = '',
    this.isTop = false,
    this.previewReplies = const <BiliCommentItem>[],
    this.imageUrls = const <String>[],
    this.emoteUrls = const <String, String>{},
  });

  final int rpid;
  final int oid;
  final int type;
  final int root;
  final int parent;
  final int ctime;
  final int like;

  /// 该主评论下的二级回复总数。
  final int rcount;
  final String message;
  final BiliCommentMember member;
  final String location;
  final bool isTop;
  final List<BiliCommentItem> previewReplies;
  final List<String> imageUrls;
  final Map<String, String> emoteUrls;

  static String? _imageUrl(Object? value) {
    if (value is! String) return null;
    final url = normalizeBiliImageUrl(value);
    final uri = Uri.tryParse(url);
    return uri != null && uri.scheme == 'https' && uri.host.isNotEmpty
        ? url
        : null;
  }

  factory BiliCommentItem.fromJson(
    Map<String, dynamic> json, {
    bool isTop = false,
  }) {
    final content = _asMap(json['content']);
    final picture = content['picture'];
    final imageUrls = <String>{
      for (final item in _asList(content['pictures']))
        if (_imageUrl(_asMap(item)['img_src']) case final url?) url,
      if (_imageUrl(picture is Map ? picture['img_src'] ?? picture['url'] : picture)
          case final url?)
        url,
    };
    final emotes = {
      ..._asMap(content['emots']),
      ..._asMap(content['emote']),
    };
    final replyControl = _asMap(json['reply_control']);
    final subRepliesJson = _asList(json['replies']);
    return BiliCommentItem(
      rpid: _asInt(json['rpid']),
      oid: _asInt(json['oid']),
      type: _asInt(json['type'], 1),
      root: _asInt(json['root']),
      parent: _asInt(json['parent']),
      ctime: _asInt(json['ctime']),
      like: _asInt(json['like']),
      rcount: _asInt(json['rcount'], _asInt(json['count'])),
      message: _asString(content['message']),
      member: BiliCommentMember.fromJson(_asMap(json['member'])),
      location: _asString(replyControl['location']),
      isTop: isTop,
      imageUrls: List.unmodifiable(imageUrls),
      emoteUrls: Map.unmodifiable({
        for (final entry in emotes.entries)
          if (_imageUrl(_asMap(entry.value)['url']) case final url?)
            entry.key: url,
      }),
      previewReplies: [
        for (final sub in subRepliesJson)
          BiliCommentItem.fromJson(_asMap(sub)),
      ],
    );
  }
}

/// 主评论区游标分页结果（来自 `/x/v2/reply/wbi/main`）。
class BiliCommentPage {
  const BiliCommentPage({
    required this.replies,
    required this.topReplies,
    required this.nextCursor,
    required this.nextOffset,
    required this.isEnd,
    required this.totalCount,
    required this.mode,
  });

  final List<BiliCommentItem> replies;
  final List<BiliCommentItem> topReplies;

  /// 旧式游标序号（`cursor.next`）。
  final int nextCursor;

  /// 新式分页游标（`cursor.pagination_reply.next_offset`，非空时优先透传）。
  final String nextOffset;
  final bool isEnd;
  final int totalCount;
  final int mode;

  bool get hasMore =>
      !isEnd && (nextOffset.isNotEmpty || nextCursor > 0);

  factory BiliCommentPage.fromMainJson(Map<String, dynamic> data) {
    final cursor = _asMap(data['cursor']);
    final paginationReply = _asMap(cursor['pagination_reply']);
    final topReplies = <BiliCommentItem>[];

    // 兼容 top_replies 数组与 top.upper 对象两种置顶结构。
    for (final item in _asList(data['top_replies'])) {
      topReplies.add(BiliCommentItem.fromJson(_asMap(item), isTop: true));
    }
    final topMap = _asMap(data['top']);
    final upperTop = _asMap(topMap['upper']);
    if (upperTop.isNotEmpty) {
      final parsedUpper = BiliCommentItem.fromJson(upperTop, isTop: true);
      if (!topReplies.any((item) => item.rpid == parsedUpper.rpid)) {
        topReplies.add(parsedUpper);
      }
    }

    final replies = [
      for (final item in _asList(data['replies']))
        BiliCommentItem.fromJson(_asMap(item)),
    ];

    return BiliCommentPage(
      replies: replies,
      topReplies: topReplies,
      nextCursor: _asInt(cursor['next']),
      nextOffset: _asString(paginationReply['next_offset']),
      isEnd: cursor['is_end'] == true,
      totalCount: _asInt(cursor['all_count']),
      mode: _asInt(cursor['mode'], 3),
    );
  }
}

/// 二级回复分页结果（来自 `/x/v2/reply/reply`）。
class BiliSubReplyPage {
  const BiliSubReplyPage({
    required this.replies,
    required this.page,
    required this.pageSize,
    required this.totalCount,
    this.root,
  });

  final BiliCommentItem? root;
  final List<BiliCommentItem> replies;
  final int page;
  final int pageSize;
  final int totalCount;

  bool get hasMore => page * pageSize < totalCount && replies.isNotEmpty;

  factory BiliSubReplyPage.fromJson(Map<String, dynamic> data) {
    final pageMap = _asMap(data['page']);
    final rootMap = _asMap(data['root']);
    return BiliSubReplyPage(
      root: rootMap.isEmpty ? null : BiliCommentItem.fromJson(rootMap),
      replies: [
        for (final item in _asList(data['replies']))
          BiliCommentItem.fromJson(_asMap(item)),
      ],
      page: _asInt(pageMap['num'], 1),
      pageSize: _asInt(pageMap['size'], 10),
      totalCount: _asInt(pageMap['count']),
    );
  }
}

// ============================================================================
// 弹幕原始模型（XML 解析中间态 → Kazumi DanmakuEntry）
// ============================================================================

class BiliRawDanmaku {
  const BiliRawDanmaku({
    required this.timeSeconds,
    required this.mode,
    required this.fontSize,
    required this.colorInt,
    required this.sendTimestamp,
    required this.pool,
    required this.userHash,
    required this.dmid,
    required this.text,
  });

  final double timeSeconds;

  /// B 站模式：1/2/3=滚动，4=底部，5=顶部，6=逆向，7=高级。
  final int mode;
  final int fontSize;
  final int colorInt;
  final int sendTimestamp;
  final int pool;
  final String userHash;
  final String dmid;
  final String text;

  /// 转换为 Kazumi 现有弹幕渲染层使用的 [DanmakuEntry]。
  DanmakuEntry toDanmakuEntry() {
    final mappedType = switch (mode) {
      4 => 4,
      5 => 5,
      _ => 1,
    };
    return DanmakuEntry(
      message: text,
      time: timeSeconds,
      type: mappedType,
      color: generateDanmakuColor(colorInt),
      source: '[BiliBili]',
    );
  }
}
