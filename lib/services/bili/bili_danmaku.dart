// B 站视频弹幕拉取（XML 优先，支持 raw deflate / zlib / gzip 解压）与 Kazumi 模型转换。
//
// 弹幕 XML 格式与端点参考 SocialSisterYi/bilibili-API-collect 及 PiliPala（GPL-3.0）。

import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:kazumi/modules/danmaku/danmaku_module.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_models.dart';

class BiliDanmakuService {
  BiliDanmakuService(this._client);

  final BiliClient _client;

  static String commentXmlUrl(int cid) =>
      '${BiliClient.commentBaseUrl}/$cid.xml';

  static String listSoUrl(int cid) =>
      '${BiliClient.apiBaseUrl}/x/v1/dm/list.so?oid=$cid';

  static final RegExp _danmakuTagPattern = RegExp(
    r'''<d\b[^>]*\bp\s*=\s*["']([^"']+)["'][^>]*>([\s\S]*?)</d>''',
    caseSensitive: false,
  );

  /// 拉取指定 `cid` 的原始 B 站 XML 弹幕（优先 `comment.bilibili.com/{cid}.xml`，失败回退 `list.so`）。
  Future<List<BiliRawDanmaku>> fetchRawDanmaku(
    int cid, {
    CancelToken? cancelToken,
  }) async {
    if (cid <= 0) {
      throw const BiliException(
        kind: BiliErrorKind.badRequest,
        message: '弹幕 cid 无效',
      );
    }

    BiliException? firstError;
    for (final url in <String>[commentXmlUrl(cid), listSoUrl(cid)]) {
      try {
        final response = await _client.getRawResponse<List<int>>(
          url,
          includeCookies: false,
          responseType: ResponseType.bytes,
          extraHeaders: const <String, String>{
            'Accept': 'application/xml, text/xml, */*',
            // 请求原始字节，避免与服务端 deflate 行为冲突；由 decodeDanmakuXmlBytes 统一解压。
            'Accept-Encoding': 'deflate, gzip, identity',
          },
          cancelToken: cancelToken,
        );
        final bytes = response.data;
        if (bytes == null || bytes.isEmpty) {
          continue;
        }
        final xml = decodeDanmakuXmlBytes(bytes);
        if (xml.contains('<d ') || xml.contains('<i>') || xml.contains('<i ')) {
          return parseDanmakuXml(xml);
        }
      } on BiliException catch (e) {
        if (e.kind == BiliErrorKind.cancelled) {
          rethrow;
        }
        firstError ??= e;
      }
    }

    if (firstError != null) {
      throw firstError;
    }
    return const <BiliRawDanmaku>[];
  }

  /// 拉取并直接转换为 Kazumi 播放器弹幕渲染层可用的 [DanmakuEntry] 列表。
  Future<List<DanmakuEntry>> fetchDanmakuEntries(
    int cid, {
    CancelToken? cancelToken,
  }) async {
    final raw = await fetchRawDanmaku(cid, cancelToken: cancelToken);
    return toKazumiDanmakus(raw);
  }

  /// 拉取并按秒分桶，直接对接 Kazumi `player_danmaku_controller`。
  Future<Map<int, List<DanmakuEntry>>> fetchDanmakuBySecond(
    int cid, {
    CancelToken? cancelToken,
  }) async {
    final entries = await fetchDanmakuEntries(cid, cancelToken: cancelToken);
    return groupDanmakuBySecond(entries);
  }

  /// 自动识别并解压 B 站弹幕字节流（兼容明文 UTF-8、gzip、raw deflate、zlib）。
  static String decodeDanmakuXmlBytes(List<int> bytes) {
    if (bytes.isEmpty) {
      return '';
    }

    // 1. 已经是明文 XML（兼容 UTF-8 BOM）。
    if (_looksLikePlainXml(bytes)) {
      return utf8.decode(bytes, allowMalformed: true);
    }

    // 2. GZIP 魔数 0x1F 0x8B。
    if (bytes.length >= 2 && bytes[0] == 0x1F && bytes[1] == 0x8B) {
      try {
        return utf8.decode(gzip.decode(bytes), allowMalformed: true);
      } catch (_) {}
    }

    // 3. B 站 list.so 与 comment.bilibili.com 常见的 raw deflate（无 zlib 头）。
    try {
      final inflated = ZLibDecoder(raw: true).convert(bytes);
      return utf8.decode(inflated, allowMalformed: true);
    } catch (_) {}

    // 4. 标准 zlib 封装的 deflate。
    try {
      final inflated = ZLibDecoder(raw: false).convert(bytes);
      return utf8.decode(inflated, allowMalformed: true);
    } catch (_) {}

    // 5. 兜底按 UTF-8 宽容解码。
    return utf8.decode(bytes, allowMalformed: true);
  }

  static bool _looksLikePlainXml(List<int> bytes) {
    var offset = 0;
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      offset = 3;
    }
    while (offset < bytes.length &&
        (bytes[offset] == 0x20 ||
            bytes[offset] == 0x09 ||
            bytes[offset] == 0x0A ||
            bytes[offset] == 0x0D)) {
      offset++;
    }
    return offset < bytes.length && bytes[offset] == 0x3C; // '<'
  }

  /// 解析 B 站标准弹幕 XML：
  /// `<d p="time,mode,size,color,timestamp,pool,userHash,dmid">text</d>`
  static List<BiliRawDanmaku> parseDanmakuXml(String xml) {
    if (xml.trim().isEmpty) {
      return const <BiliRawDanmaku>[];
    }
    final result = <BiliRawDanmaku>[];
    for (final match in _danmakuTagPattern.allMatches(xml)) {
      final attr = match.group(1) ?? '';
      final rawText = match.group(2) ?? '';
      final text = unescapeBiliXmlEntities(rawText).trim();
      if (text.isEmpty) {
        continue;
      }

      final parts = attr.split(',');
      if (parts.length < 4) {
        continue;
      }
      final timeSeconds = double.tryParse(parts[0].trim());
      final mode = int.tryParse(parts[1].trim());
      final fontSize = int.tryParse(parts[2].trim()) ?? 25;
      final colorInt = int.tryParse(parts[3].trim()) ?? 0xFFFFFF;
      if (timeSeconds == null ||
          mode == null ||
          !timeSeconds.isFinite ||
          timeSeconds < 0) {
        continue;
      }
      // 跳过高级/代码/BAS 弹幕（mode 7/8/9），避免将原始 JSON 数组当滚动字幕渲染。
      if (mode >= 7) {
        continue;
      }

      final sendTimestamp =
          parts.length > 4 ? (int.tryParse(parts[4].trim()) ?? 0) : 0;
      final pool = parts.length > 5 ? (int.tryParse(parts[5].trim()) ?? 0) : 0;
      final userHash = parts.length > 6 ? parts[6].trim() : '';
      final dmid = parts.length > 7 ? parts[7].trim() : '';

      result.add(
        BiliRawDanmaku(
          timeSeconds: timeSeconds,
          mode: mode,
          fontSize: fontSize,
          colorInt: colorInt,
          sendTimestamp: sendTimestamp,
          pool: pool,
          userHash: userHash,
          dmid: dmid,
          text: text,
        ),
      );
    }

    result.sort((a, b) => a.timeSeconds.compareTo(b.timeSeconds));
    return result;
  }

  /// 将原始 B 站弹幕列表转换为 Kazumi 现有 [DanmakuEntry] 列表。
  static List<DanmakuEntry> toKazumiDanmakus(List<BiliRawDanmaku> rawList) {
    return [for (final item in rawList) item.toDanmakuEntry()];
  }

  /// 按整秒分桶，供播放器逐秒发射弹幕。
  static Map<int, List<DanmakuEntry>> groupDanmakuBySecond(
    List<DanmakuEntry> entries,
  ) {
    final buckets = <int, List<DanmakuEntry>>{};
    for (final entry in entries) {
      final second = entry.time.floor();
      buckets.putIfAbsent(second, () => <DanmakuEntry>[]).add(entry);
    }
    return buckets;
  }
}
