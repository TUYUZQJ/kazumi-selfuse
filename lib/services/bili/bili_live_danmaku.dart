// B 站直播间实时弹幕服务：支持 WebSocket 二进制分包协议（zlib protover=2）与 HTTP gethistory 轮询降级。
//
// 协议与端点规范参考以下开源资料（GPL-3.0 / 社区文档）：
// - SocialSisterYi/bilibili-API-collect (`docs/live/message_stream.md`, `getDanmuInfo`, `gethistory`)
// - guozhigq/pilipala（Copyright (c) guozhigq, GPL-3.0）
// - CKopoer/BiliSail（Copyright (c) CKopoer, GPL-3.0）

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/logging/logger.dart';

/// 直播间单条弹幕消息（用于轻量列表渲染）。
class BiliLiveDanmakuMessage {
  const BiliLiveDanmakuMessage({
    required this.id,
    required this.uid,
    required this.uname,
    required this.text,
    this.timestampMs = 0,
    this.colorInt = 0xFFFFFF,
    this.medalName = '',
    this.medalLevel = 0,
    this.isSystem = false,
  });

  final String id;
  final int uid;
  final String uname;
  final String text;
  final int timestampMs;
  final int colorInt;
  final String medalName;
  final int medalLevel;
  final bool isSystem;

  /// 解析 `/xlive/web-room/v1/dM/gethistory` 中的单条历史弹幕。
  factory BiliLiveDanmakuMessage.fromHistoryJson(Map<String, dynamic> json) {
    final uid = _asInt(json['uid']);
    final uname = (json['nickname'] ?? '').toString().trim();
    final text = (json['text'] ?? '').toString().trim();
    final timeline = (json['timeline'] ?? '').toString().trim();
    final idStr = (json['id_str'] ?? '').toString().trim();
    final rawRnd = (json['rnd'] ?? '').toString().trim();
    final rnd = (rawRnd.isNotEmpty && rawRnd != '0') ? rawRnd : '';
    final medalRaw = json['medal'];
    var medalName = '';
    var medalLevel = 0;
    if (medalRaw is List && medalRaw.length >= 2) {
      medalLevel = _asInt(medalRaw[0]);
      medalName = (medalRaw[1] ?? '').toString().trim();
    }
    final id = idStr.isNotEmpty
        ? 'msg:$idStr'
        : (rnd.isNotEmpty ? 'hist:$rnd:$uid' : 'hist:$timeline:$uid:$text');
    return BiliLiveDanmakuMessage(
      id: id,
      uid: uid,
      uname: uname.isNotEmpty ? uname : '观众',
      text: text,
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      medalName: medalName,
      medalLevel: medalLevel,
    );
  }

  /// 解析 WebSocket `DANMU_MSG` 推送 JSON。
  static BiliLiveDanmakuMessage? tryFromDanmuMsgJson(Map<String, dynamic> json) {
    final cmd = (json['cmd'] ?? '').toString();
    if (!cmd.startsWith('DANMU_MSG')) {
      return null;
    }
    final info = json['info'];
    if (info is! List || info.length < 3) {
      return null;
    }
    final text = (info[1] ?? '').toString().trim();
    if (text.isEmpty) {
      return null;
    }
    final userPart = info[2];
    final uid = userPart is List && userPart.isNotEmpty ? _asInt(userPart[0]) : 0;
    final uname = userPart is List && userPart.length > 1
        ? (userPart[1] ?? '').toString().trim()
        : '';

    var colorInt = 0xFFFFFF;
    var tsMs = DateTime.now().millisecondsSinceEpoch;
    String msgId = '';
    final metaPart = info[0];
    if (metaPart is List) {
      if (metaPart.length > 3) {
        final parsedColor = _asInt(metaPart[3]);
        if (parsedColor > 0) colorInt = parsedColor;
      }
      if (metaPart.length > 4) {
        final parsedTs = _asInt(metaPart[4]);
        if (parsedTs > 0) tsMs = parsedTs;
      }
      if (metaPart.length > 15 && metaPart[15] is Map) {
        final extraMap = metaPart[15] as Map;
        final extraStr = (extraMap['extra'] ?? '').toString();
        if (extraStr.startsWith('{')) {
          try {
            final extraJson = jsonDecode(extraStr);
            if (extraJson is Map) {
              msgId = (extraJson['id_str'] ?? '').toString().trim();
            }
          } catch (_) {}
        }
      }
    }

    var medalName = '';
    var medalLevel = 0;
    if (info.length > 3 && info[3] is List) {
      final medal = info[3] as List;
      if (medal.length >= 2) {
        medalLevel = _asInt(medal[0]);
        medalName = (medal[1] ?? '').toString().trim();
      }
    }

    final resolvedId = msgId.isNotEmpty ? 'msg:$msgId' : 'ws:$tsMs:$uid:$text';
    return BiliLiveDanmakuMessage(
      id: resolvedId,
      uid: uid,
      uname: uname.isNotEmpty ? uname : '观众',
      text: text,
      timestampMs: tsMs,
      colorInt: colorInt,
      medalName: medalName,
      medalLevel: medalLevel,
    );
  }

  static int _asInt(dynamic value, [int fallback = 0]) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim()) ?? fallback;
    return fallback;
  }
}

/// 直播弹幕服务器节点信息（来自 `getDanmuInfo`）。
class BiliLiveDanmuHost {
  const BiliLiveDanmuHost({
    required this.host,
    required this.wssPort,
    this.wsPort = 2244,
    this.port = 2243,
  });

  final String host;
  final int wssPort;
  final int wsPort;
  final int port;

  String get wssUri => 'wss://$host:$wssPort/sub';

  factory BiliLiveDanmuHost.fromJson(Map<String, dynamic> json) {
    int parseInt(dynamic v, int fallback) {
      if (v is int) return v;
      if (v is num) return v.toInt();
      if (v is String) return int.tryParse(v.trim()) ?? fallback;
      return fallback;
    }

    return BiliLiveDanmuHost(
      host: (json['host'] ?? '').toString().trim(),
      wssPort: parseInt(json['wss_port'], 443),
      wsPort: parseInt(json['ws_port'], 2244),
      port: parseInt(json['port'], 2243),
    );
  }
}

/// `getDanmuInfo` 解析结果（token 为敏感鉴权字段，严禁写入日志）。
class BiliLiveDanmuInfo {
  const BiliLiveDanmuInfo({
    required this.token,
    required this.hostList,
  });

  final String token;
  final List<BiliLiveDanmuHost> hostList;

  @override
  String toString() =>
      'BiliLiveDanmuInfo(hasToken: ${token.isNotEmpty}, hosts: ${hostList.length})';
}

/// 解码后的单帧数据（包含弹幕消息、可选人气值与鉴权回包码）。
class BiliLiveDecodedFrame {
  const BiliLiveDecodedFrame({
    this.messages = const <BiliLiveDanmakuMessage>[],
    this.popularity,
    this.isAuthReply = false,
    this.authReplyCode,
    this.hasUnsupportedCompression = false,
  });

  final List<BiliLiveDanmakuMessage> messages;
  final int? popularity;
  final bool isAuthReply;
  final int? authReplyCode;
  final bool hasUnsupportedCompression;
}

class _BoundedInflateLimitExceeded implements Exception {
  const _BoundedInflateLimitExceeded();
}

class _BoundedByteSink implements Sink<List<int>> {
  _BoundedByteSink(this.maxBytes);

  final int maxBytes;
  final BytesBuilder _builder = BytesBuilder(copy: false);

  @override
  void add(List<int> data) {
    if (_builder.length + data.length > maxBytes) {
      throw const _BoundedInflateLimitExceeded();
    }
    _builder.add(data);
  }

  @override
  void close() {}

  Uint8List takeBytes() => _builder.takeBytes();
}

/// B 站直播 WebSocket 二进制分包编解码器（支持 protover=0 明文与 protover=2 zlib 压缩，限制解压上限防炸弹）。
abstract final class BiliLiveDanmakuPacketCodec {
  static const int headerLength = 16;

  static const int protoPlainJson = 0;
  static const int protoInt32 = 1;
  static const int protoZlib = 2;
  static const int protoBrotli = 3;

  static const int maxInflatedBytesPerFrame = 2 * 1024 * 1024;
  static const int maxPacketsPerFrame = 500;

  static const int opHeartbeat = 2;
  static const int opHeartbeatReply = 3;
  static const int opMessage = 5;
  static const int opAuth = 7;
  static const int opAuthReply = 8;

  /// 编码标准 16 字节头部 + 负载。
  static Uint8List encodePacket({
    required int operation,
    required List<int> body,
    int protocolVersion = protoInt32,
    int sequence = 1,
  }) {
    final totalLength = headerLength + body.length;
    final data = ByteData(totalLength);
    data.setUint32(0, totalLength, Endian.big);
    data.setUint16(4, headerLength, Endian.big);
    data.setUint16(6, protocolVersion, Endian.big);
    data.setUint32(8, operation, Endian.big);
    data.setUint32(12, sequence, Endian.big);
    final bytes = data.buffer.asUint8List();
    if (body.isNotEmpty) {
      bytes.setRange(headerLength, totalLength, body);
    }
    return bytes;
  }

  /// 构造鉴权包（`op=7`，默认 `protover=2` 请求 zlib 压缩，无需额外第三方依赖）。
  static Uint8List encodeAuthPacket({
    required int roomId,
    int uid = 0,
    String token = '',
    String buvid = '',
    int protover = protoZlib,
  }) {
    final payload = <String, Object?>{
      'uid': uid,
      'roomid': roomId,
      'protover': protover,
      'platform': 'web',
      'type': 2,
      if (buvid.trim().isNotEmpty) 'buvid': buvid.trim(),
      if (token.trim().isNotEmpty) 'key': token.trim(),
    };
    return encodePacket(
      operation: opAuth,
      protocolVersion: protoInt32,
      body: utf8.encode(jsonEncode(payload)),
    );
  }

  /// 构造 30 秒心跳包（`op=2`）。
  static Uint8List encodeHeartbeatPacket() {
    return encodePacket(
      operation: opHeartbeat,
      protocolVersion: protoInt32,
      body: utf8.encode('[object Object]'),
    );
  }

  static Uint8List? _inflateZlibBounded(Uint8List compressed, int maxBytes) {
    try {
      final collector = _BoundedByteSink(maxBytes);
      final sink = ZLibDecoder().startChunkedConversion(collector);
      sink.add(compressed);
      sink.close();
      return collector.takeBytes();
    } on _BoundedInflateLimitExceeded {
      return null;
    } catch (_) {
      return null;
    }
  }

  /// 解码服务端推送的二进制帧（自动展开 zlib 压缩的多包合帧，带解压字节上限与包数上限）。
  static BiliLiveDecodedFrame decodeFrame(Uint8List bytes) {
    final messages = <BiliLiveDanmakuMessage>[];
    int? popularity;
    var isAuthReply = false;
    int? authReplyCode;
    var hasUnsupportedCompression = false;
    var remainingInflateBudget = maxInflatedBytesPerFrame;
    var packetCount = 0;

    void walk(Uint8List buffer, {int depth = 0}) {
      if (depth > 3 || buffer.length < headerLength) {
        return;
      }
      final view = ByteData.sublistView(buffer);
      var offset = 0;
      while (offset + headerLength <= buffer.length) {
        if (packetCount >= maxPacketsPerFrame) {
          break;
        }
        packetCount++;
        final packetLength = view.getUint32(offset, Endian.big);
        final hdrLen = view.getUint16(offset + 4, Endian.big);
        final protover = view.getUint16(offset + 6, Endian.big);
        final operation = view.getUint32(offset + 8, Endian.big);

        if (packetLength < headerLength ||
            hdrLen < headerLength ||
            packetLength > buffer.length - offset ||
            hdrLen > packetLength) {
          break;
        }

        final bodyStart = offset + hdrLen;
        final bodyEnd = offset + packetLength;
        final body = Uint8List.sublistView(buffer, bodyStart, bodyEnd);

        if (operation == opAuthReply) {
          isAuthReply = true;
          if (body.isNotEmpty) {
            try {
              final decoded =
                  jsonDecode(utf8.decode(body, allowMalformed: true));
              if (decoded is Map && decoded.containsKey('code')) {
                final rawCode = decoded['code'];
                if (rawCode is int) {
                  authReplyCode = rawCode;
                } else if (rawCode is num) {
                  authReplyCode = rawCode.toInt();
                } else if (rawCode is String) {
                  authReplyCode = int.tryParse(rawCode.trim());
                }
              }
            } catch (_) {}
          }
        } else if (operation == opHeartbeatReply && body.length >= 4) {
          popularity = ByteData.sublistView(body).getUint32(0, Endian.big);
        } else if (operation == opMessage) {
          if (protover == protoZlib) {
            if (remainingInflateBudget > 0) {
              final inflated =
                  _inflateZlibBounded(body, remainingInflateBudget);
              if (inflated != null) {
                remainingInflateBudget -= inflated.length;
                walk(inflated, depth: depth + 1);
              }
            }
          } else if (protover == protoBrotli) {
            hasUnsupportedCompression = true;
          } else if (protover == protoPlainJson) {
            try {
              final decoded =
                  jsonDecode(utf8.decode(body, allowMalformed: true));
              if (decoded is Map) {
                final map = decoded.map((k, v) => MapEntry(k.toString(), v));
                final msg = BiliLiveDanmakuMessage.tryFromDanmuMsgJson(map);
                if (msg != null) {
                  messages.add(msg);
                }
              }
            } catch (_) {}
          }
        }

        offset += packetLength;
      }
    }

    walk(bytes);
    return BiliLiveDecodedFrame(
      messages: messages,
      popularity: popularity,
      isAuthReply: isAuthReply,
      authReplyCode: authReplyCode,
      hasUnsupportedCompression: hasUnsupportedCompression,
    );
  }
}

/// 直播弹幕 HTTP 接口封装（历史弹幕 + 弹幕服务器节点信息）。
class BiliLiveDanmakuService {
  BiliLiveDanmakuService(this._client);

  static const String danmuInfoEndpoint =
      '${BiliClient.liveApiBaseUrl}/xlive/web-room/v1/index/getDanmuInfo';
  static const String historyEndpoint =
      '${BiliClient.liveApiBaseUrl}/xlive/web-room/v1/dM/gethistory';

  final BiliClient _client;

  BiliClient get client => _client;

  /// 拉取直播间最近历史弹幕（用于首屏填充与 WebSocket 不可用时的轮询降级）。
  Future<List<BiliLiveDanmakuMessage>> fetchHistory(
    int roomId, {
    CancelToken? cancelToken,
  }) async {
    if (roomId <= 0) {
      return const <BiliLiveDanmakuMessage>[];
    }
    final data = await _client.getJson(
      historyEndpoint,
      queryParameters: <String, Object?>{'roomid': roomId},
      referer: BiliClient.liveReferer,
      cancelToken: cancelToken,
    );
    if (data is! Map) {
      return const <BiliLiveDanmakuMessage>[];
    }
    final roomList = data['room'];
    if (roomList is! List) {
      return const <BiliLiveDanmakuMessage>[];
    }
    final messages = <BiliLiveDanmakuMessage>[];
    for (final item in roomList) {
      if (item is Map) {
        final msg = BiliLiveDanmakuMessage.fromHistoryJson(
          item.map((k, v) => MapEntry(k.toString(), v)),
        );
        if (msg.text.isNotEmpty) {
          messages.add(msg);
        }
      }
    }
    return messages;
  }

  /// 获取直播间 WebSocket 弹幕服务器列表与认证 Token。
  Future<BiliLiveDanmuInfo> fetchDanmuInfo(
    int roomId, {
    CancelToken? cancelToken,
  }) async {
    final data = await _client.getJson(
      danmuInfoEndpoint,
      queryParameters: <String, Object?>{
        'id': roomId,
        'type': 0,
      },
      referer: BiliClient.liveReferer,
      signWbi: true,
      requireBuvid3: true,
      cancelToken: cancelToken,
    );
    if (data is! Map) {
      throw const BiliException(
        kind: BiliErrorKind.parseError,
        message: '直播弹幕节点响应格式异常',
      );
    }
    final token = (data['token'] ?? '').toString().trim();
    final hosts = <BiliLiveDanmuHost>[];
    final hostList = data['host_list'];
    if (hostList is List) {
      for (final item in hostList) {
        if (item is Map) {
          final parsed = BiliLiveDanmuHost.fromJson(
            item.map((k, v) => MapEntry(k.toString(), v)),
          );
          if (parsed.host.isNotEmpty) {
            hosts.add(parsed);
          }
        }
      }
    }
    return BiliLiveDanmuInfo(token: token, hostList: hosts);
  }
}

/// 直播弹幕连接状态。
enum BiliLiveDanmakuConnectionState {
  idle,
  connecting,
  connectedWs,
  pollingFallback,
  error,
}

/// 抽象的 WebSocket 通道，便于单元测试注入 Fake 实时消息流。
abstract class BiliLiveSocketConnection {
  Stream<Uint8List> get stream;
  void add(Uint8List bytes);
  Future<void> close();
}

class _DartIoLiveSocketConnection implements BiliLiveSocketConnection {
  _DartIoLiveSocketConnection(this._socket)
      : _controller = StreamController<Uint8List>.broadcast() {
    _sub = _socket.listen(
      (event) {
        if (_controller.isClosed) return;
        if (event is Uint8List) {
          _controller.add(event);
        } else if (event is List<int>) {
          _controller.add(Uint8List.fromList(event));
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!_controller.isClosed) {
          _controller.addError(error, stackTrace);
        }
      },
      onDone: () {
        if (!_controller.isClosed) {
          unawaited(_controller.close());
        }
      },
    );
  }

  final WebSocket _socket;
  final StreamController<Uint8List> _controller;
  late final StreamSubscription<dynamic> _sub;

  @override
  Stream<Uint8List> get stream => _controller.stream;

  @override
  void add(Uint8List bytes) {
    _socket.add(bytes);
  }

  @override
  Future<void> close() async {
    await _sub.cancel();
    try {
      await _socket.close();
    } catch (_) {}
    if (!_controller.isClosed) {
      await _controller.close();
    }
  }
}

typedef BiliLiveSocketConnector = Future<BiliLiveSocketConnection> Function(
  String url,
  Map<String, String> headers,
);

/// 直播间实时弹幕控制器：按鉴权回包码确认连通，断线指数退避重连，失败时自动降级轮询。
class BiliLiveDanmakuController extends ChangeNotifier {
  BiliLiveDanmakuController({
    required this.roomId,
    required this.service,
    this.uid = 0,
    this.maxMessages = 300,
    this.pollInterval = const Duration(seconds: 4),
    this.heartbeatInterval = const Duration(seconds: 30),
    this.authTimeout = const Duration(seconds: 6),
    this.initialReconnectDelay = const Duration(seconds: 2),
    this.maxReconnectDelay = const Duration(seconds: 60),
    this.maxReconnectAttempts = 8,
    BiliLiveSocketConnector? socketConnector,
  }) : _effectiveRoomId = roomId,
       _socketConnector = socketConnector ?? _defaultSocketConnector;

  final int roomId;
  final BiliLiveDanmakuService service;
  final int uid;
  final int maxMessages;
  final Duration pollInterval;
  final Duration heartbeatInterval;
  final Duration authTimeout;
  final Duration initialReconnectDelay;
  final Duration maxReconnectDelay;
  final int maxReconnectAttempts;
  final BiliLiveSocketConnector _socketConnector;

  int _effectiveRoomId;
  int _sessionId = 0;
  bool _pollInFlight = false;
  bool _wsReconnectInFlight = false;
  bool _unsupportedCompressionDetected = false;
  int _reconnectAttempts = 0;

  int get effectiveRoomId => _effectiveRoomId;
  int get reconnectAttempts => _reconnectAttempts;

  /// 计算第 [attempt] 次（从 0 开始）断线重连的指数退避延迟。
  Duration computeReconnectDelay(int attempt) {
    final safeAttempt = attempt < 0 ? 0 : (attempt > 10 ? 10 : attempt);
    final multiplier = 1 << safeAttempt;
    final rawMs = initialReconnectDelay.inMilliseconds * multiplier;
    final maxMs = maxReconnectDelay.inMilliseconds;
    final clampedMs = maxMs > 0 && rawMs > maxMs ? maxMs : rawMs;
    return Duration(milliseconds: clampedMs < 0 ? 0 : clampedMs);
  }

  /// 当直播间传入的是短号（如 `6`）而 `getRoomPlayInfo` 解析出真实长号时，切换至真实房号重连。
  Future<void> updateResolvedRoomId(int resolvedRoomId) async {
    if (_disposed || resolvedRoomId <= 0 || resolvedRoomId == _effectiveRoomId) {
      return;
    }
    _effectiveRoomId = resolvedRoomId;
    if (_state != BiliLiveDanmakuConnectionState.idle) {
      await start();
    }
  }

  final List<BiliLiveDanmakuMessage> _messages = <BiliLiveDanmakuMessage>[];
  final Set<String> _seenIds = <String>{};

  BiliLiveDanmakuConnectionState _state = BiliLiveDanmakuConnectionState.idle;
  int? _popularity;
  Object? _lastError;
  bool _disposed = false;

  BiliLiveSocketConnection? _socket;
  StreamSubscription<Uint8List>? _socketSub;
  Timer? _heartbeatTimer;
  Timer? _pollTimer;
  Timer? _reconnectTimer;
  Completer<bool>? _pendingAuthCompleter;
  CancelToken? _cancelToken;

  List<BiliLiveDanmakuMessage> get messages =>
      List<BiliLiveDanmakuMessage>.unmodifiable(_messages);
  BiliLiveDanmakuConnectionState get connectionState => _state;
  int? get popularity => _popularity;
  Object? get lastError => _lastError;

  static Future<BiliLiveSocketConnection> _defaultSocketConnector(
    String url,
    Map<String, String> headers,
  ) async {
    final socket = await WebSocket.connect(
      url,
      headers: headers,
    ).timeout(const Duration(seconds: 10));
    socket.pingInterval = const Duration(seconds: 30);
    return _DartIoLiveSocketConnection(socket);
  }

  int _resolveAuthUid() {
    if (uid > 0) {
      return uid;
    }
    return int.tryParse(service.client.currentCredentials.dedeUserId.trim()) ??
        0;
  }

  /// 启动直播弹幕连接：先拉历史填充首屏，再尝试 WSS；WSS 失败自动降级 HTTP 轮询。
  Future<void> start() async {
    if (_disposed || _effectiveRoomId <= 0) return;
    final session = ++_sessionId;
    await _stopInternal(bumpSession: false);
    if (_disposed || session != _sessionId) return;
    final token = CancelToken();
    _cancelToken = token;
    _lastError = null;
    _setState(BiliLiveDanmakuConnectionState.connecting);

    // 1. 先拉取最近历史弹幕填充首屏。
    var historyFailed = false;
    try {
      final history = await service.fetchHistory(
        _effectiveRoomId,
        cancelToken: token,
      );
      if (_disposed || session != _sessionId || token.isCancelled) return;
      appendMessages(history);
    } catch (e) {
      if (_disposed || session != _sessionId || token.isCancelled) return;
      historyFailed = true;
      _lastError = e;
      KazumiLogger().w(
        'BiliLiveDanmaku: history bootstrap failed',
        error: redactBiliSecrets(e.toString()),
      );
    }

    // 2. 尝试连接 WebSocket 实时通道（需收到 opAuthReply code=0 才算真正连通）。
    final wsConnected = await _tryConnectWebSocket(
      session: session,
      cancelToken: token,
    );
    if (_disposed || session != _sessionId || token.isCancelled) return;
    if (!wsConnected) {
      if (historyFailed && _messages.isEmpty) {
        _setState(BiliLiveDanmakuConnectionState.error);
      } else {
        _startPollingFallback(session: session);
        if (!_unsupportedCompressionDetected) {
          _scheduleWsReconnect(session: session);
        }
      }
    }
  }

  Future<bool> _tryConnectWebSocket({
    required int session,
    required CancelToken cancelToken,
  }) async {
    try {
      final info = await service.fetchDanmuInfo(
        _effectiveRoomId,
        cancelToken: cancelToken,
      );
      if (_disposed ||
          session != _sessionId ||
          cancelToken.isCancelled ||
          info.hostList.isEmpty ||
          info.token.isEmpty) {
        return false;
      }
      final headers = service.client.buildPlaybackHeaders(
        referer: BiliClient.liveReferer,
      );
      final buvid = service.client.currentCredentials.buvid3;
      final authUid = _resolveAuthUid();

      for (final targetHost in info.hostList) {
        if (_disposed || session != _sessionId || cancelToken.isCancelled) {
          return false;
        }
        BiliLiveSocketConnection? socket;
        StreamSubscription<Uint8List>? sub;
        Completer<bool>? authCompleter;
        var socketClosedDuringHandshake = false;
        try {
          socket = await _socketConnector(targetHost.wssUri, headers);
          if (_disposed || session != _sessionId || cancelToken.isCancelled) {
            await socket.close();
            return false;
          }

          authCompleter = Completer<bool>();
          _pendingAuthCompleter = authCompleter;
          final currentSocket = socket;
          final currentAuthCompleter = authCompleter;

          sub = socket.stream.listen(
            (bytes) => _onSocketBytes(
              bytes,
              session: session,
              onAuthResult: currentAuthCompleter.isCompleted
                  ? null
                  : (ok) {
                      if (!currentAuthCompleter.isCompleted) {
                        currentAuthCompleter.complete(ok);
                      }
                    },
            ),
            onError: (_) {
              socketClosedDuringHandshake = true;
              if (!currentAuthCompleter.isCompleted) {
                currentAuthCompleter.complete(false);
                return;
              }
              if (!_disposed &&
                  session == _sessionId &&
                  identical(_socket, currentSocket)) {
                _handleSocketClosed(session: session, allowReconnect: true);
              }
            },
            onDone: () {
              socketClosedDuringHandshake = true;
              if (!currentAuthCompleter.isCompleted) {
                currentAuthCompleter.complete(false);
                return;
              }
              if (!_disposed &&
                  session == _sessionId &&
                  identical(_socket, currentSocket)) {
                _handleSocketClosed(session: session, allowReconnect: true);
              }
            },
            cancelOnError: true,
          );

          socket.add(
            BiliLiveDanmakuPacketCodec.encodeAuthPacket(
              roomId: _effectiveRoomId,
              uid: authUid,
              token: info.token,
              buvid: buvid,
            ),
          );

          // 必须等到服务端返回 opAuthReply(code == 0) 才确认真正连通。
          final authed = await currentAuthCompleter.future.timeout(
            authTimeout,
            onTimeout: () => false,
          );
          if (identical(_pendingAuthCompleter, currentAuthCompleter)) {
            _pendingAuthCompleter = null;
          }
          if (!authed ||
              socketClosedDuringHandshake ||
              _disposed ||
              session != _sessionId ||
              cancelToken.isCancelled) {
            await sub.cancel();
            try {
              await socket.close();
            } catch (_) {}
            if (_disposed || session != _sessionId || cancelToken.isCancelled) {
              return false;
            }
            continue;
          }

          _pollTimer?.cancel();
          _pollTimer = null;
          _reconnectTimer?.cancel();
          _reconnectTimer = null;
          _reconnectAttempts = 0;

          _socket = socket;
          _socketSub = sub;

          _heartbeatTimer?.cancel();
          _heartbeatTimer = Timer.periodic(heartbeatInterval, (_) {
            if (!_disposed && session == _sessionId && _socket != null) {
              try {
                _socket!.add(BiliLiveDanmakuPacketCodec.encodeHeartbeatPacket());
              } catch (_) {
                _handleSocketClosed(session: session, allowReconnect: true);
              }
            }
          });

          _lastError = null;
          _setState(BiliLiveDanmakuConnectionState.connectedWs);
          return true;
        } catch (e) {
          _lastError ??= e;
          if (authCompleter != null && !authCompleter.isCompleted) {
            authCompleter.complete(false);
          }
          if (identical(_pendingAuthCompleter, authCompleter)) {
            _pendingAuthCompleter = null;
          }
          await sub?.cancel();
          if (socket != null) {
            try {
              await socket.close();
            } catch (_) {}
          }
          if (identical(_socket, socket)) {
            _socket = null;
          }
          if (identical(_socketSub, sub)) {
            _socketSub = null;
          }
          KazumiLogger().w(
            'BiliLiveDanmaku: host ${targetHost.host} connect failed, trying next',
            error: redactBiliSecrets(e.toString()),
          );
        }
      }
      return false;
    } catch (e) {
      if (_disposed || session != _sessionId || cancelToken.isCancelled) {
        return false;
      }
      _lastError ??= e;
      KazumiLogger().w(
        'BiliLiveDanmaku: websocket unavailable, falling back to polling',
        error: redactBiliSecrets(e.toString()),
      );
      return false;
    }
  }

  void _onSocketBytes(
    Uint8List bytes, {
    required int session,
    void Function(bool ok)? onAuthResult,
  }) {
    if (_disposed || session != _sessionId) return;
    final decoded = BiliLiveDanmakuPacketCodec.decodeFrame(bytes);
    if (decoded.isAuthReply) {
      if (decoded.authReplyCode == 0) {
        onAuthResult?.call(true);
      } else {
        KazumiLogger().w(
          'BiliLiveDanmaku: websocket auth rejected (code=${decoded.authReplyCode}), falling back to polling',
        );
        if (onAuthResult != null) {
          onAuthResult(false);
        } else {
          _handleSocketClosed(session: session, allowReconnect: true);
        }
        return;
      }
    }
    if (decoded.hasUnsupportedCompression && decoded.messages.isEmpty) {
      _unsupportedCompressionDetected = true;
      KazumiLogger().w(
        'BiliLiveDanmaku: received unsupported brotli frame (protover=3), falling back to polling',
      );
      if (onAuthResult != null) {
        onAuthResult(false);
      } else {
        _handleSocketClosed(session: session, allowReconnect: false);
      }
      return;
    }
    var changed = false;
    if (decoded.popularity != null && decoded.popularity != _popularity) {
      _popularity = decoded.popularity;
      changed = true;
    }
    if (decoded.messages.isNotEmpty) {
      if (_appendInternal(decoded.messages)) {
        changed = true;
      }
    }
    if (changed) {
      notifyListeners();
    }
  }

  void _handleSocketClosed({
    required int session,
    bool allowReconnect = true,
  }) {
    if (session != _sessionId) return;
    final hadSocket = _socket != null || _socketSub != null;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    final sub = _socketSub;
    _socketSub = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
    final socket = _socket;
    _socket = null;
    if (socket != null) {
      unawaited(socket.close());
    }
    if (hadSocket &&
        !_disposed &&
        _state != BiliLiveDanmakuConnectionState.idle) {
      _startPollingFallback(session: session);
      if (allowReconnect && !_unsupportedCompressionDetected) {
        _scheduleWsReconnect(session: session);
      }
    }
  }

  void _scheduleWsReconnect({required int session}) {
    if (_disposed || session != _sessionId) return;
    if (maxReconnectAttempts > 0 && _reconnectAttempts >= maxReconnectAttempts) {
      return;
    }
    if (_reconnectTimer?.isActive == true || _wsReconnectInFlight) return;
    final delay = computeReconnectDelay(_reconnectAttempts);
    _reconnectAttempts++;
    _reconnectTimer = Timer(delay, () {
      _reconnectTimer = null;
      unawaited(_attemptWsReconnect(session: session));
    });
  }

  Future<void> _attemptWsReconnect({required int session}) async {
    if (_disposed || session != _sessionId || _wsReconnectInFlight) return;
    final token = _cancelToken;
    if (token == null || token.isCancelled) return;
    _wsReconnectInFlight = true;
    var connected = false;
    try {
      connected = await _tryConnectWebSocket(
        session: session,
        cancelToken: token,
      );
    } finally {
      _wsReconnectInFlight = false;
    }
    if (_disposed || session != _sessionId || token.isCancelled) return;
    if (!connected && !_unsupportedCompressionDetected) {
      _scheduleWsReconnect(session: session);
    }
  }

  void _startPollingFallback({required int session}) {
    if (_disposed || session != _sessionId) return;
    _setState(BiliLiveDanmakuConnectionState.pollingFallback);
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(pollInterval, (_) {
      unawaited(_pollOnce(session: session));
    });
  }

  Future<void> _pollOnce({required int session}) async {
    if (_disposed || session != _sessionId || _pollInFlight) return;
    final token = _cancelToken;
    if (token == null || token.isCancelled) return;
    _pollInFlight = true;
    try {
      final fetched = await service.fetchHistory(
        _effectiveRoomId,
        cancelToken: token,
      );
      if (_disposed || session != _sessionId || token.isCancelled) return;
      appendMessages(fetched);
    } catch (_) {
    } finally {
      _pollInFlight = false;
    }
  }

  /// 增量追加弹幕（自动去重并按上限裁剪，供实时推送、轮询及单元测试复用）。
  void appendMessages(Iterable<BiliLiveDanmakuMessage> incoming) {
    if (_disposed) return;
    if (_appendInternal(incoming)) {
      notifyListeners();
    }
  }

  bool _appendInternal(Iterable<BiliLiveDanmakuMessage> incoming) {
    var added = false;
    for (final msg in incoming) {
      if (msg.text.trim().isEmpty) continue;
      if (!_seenIds.add(msg.id)) continue;
      _messages.add(msg);
      added = true;
    }
    if (_messages.length > maxMessages) {
      final overflow = _messages.length - maxMessages;
      final removed = _messages.sublist(0, overflow);
      _messages.removeRange(0, overflow);
      for (final item in removed) {
        _seenIds.remove(item.id);
      }
    }
    return added;
  }

  void _setState(BiliLiveDanmakuConnectionState next) {
    if (_state == next) return;
    _state = next;
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<void> stop() => _stopInternal(bumpSession: true);

  Future<void> _stopInternal({required bool bumpSession}) async {
    if (bumpSession) {
      _sessionId++;
    }
    _pollInFlight = false;
    _wsReconnectInFlight = false;
    _unsupportedCompressionDetected = false;
    _reconnectAttempts = 0;
    final pendingAuth = _pendingAuthCompleter;
    _pendingAuthCompleter = null;
    if (pendingAuth != null && !pendingAuth.isCompleted) {
      pendingAuth.complete(false);
    }
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _pollTimer?.cancel();
    _pollTimer = null;
    if (_cancelToken != null && !_cancelToken!.isCancelled) {
      _cancelToken!.cancel('stopped');
    }
    _cancelToken = null;
    final sub = _socketSub;
    _socketSub = null;
    await sub?.cancel();
    final socket = _socket;
    _socket = null;
    if (socket != null) {
      try {
        await socket.close();
      } catch (_) {}
    }
    if (bumpSession && !_disposed) {
      _setState(BiliLiveDanmakuConnectionState.idle);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(stop());
    super.dispose();
  }
}
