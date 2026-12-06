import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:kazumi/request/core/network_exception.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/update/update_http_client.dart';
import 'package:kazumi/services/update/update_manifest.dart';
import 'package:kazumi/services/update/update_models.dart';
import 'package:kazumi/utils/crypto.dart';
import 'package:kazumi/utils/http_headers.dart';

const int _flushThresholdBytes = 512 * 1024;
const int _progressThrottleMicros = 120 * 1000;
const int _speedWindowMicros = 1000 * 1000;

final RegExp _sha256Pattern = RegExp(r'^[a-f0-9]{64}$');
final RegExp _contentRangePattern = RegExp(
  r'^bytes\s+(\d+)-(\d+)/(\d+|\*)$',
  caseSensitive: false,
);

enum UpdateDownloadStage {
  downloading,
  verifying,
  completed,
}

class UpdateDownloadProgress {
  const UpdateDownloadProgress({
    required this.receivedBytes,
    required this.totalBytes,
    required this.bytesPerSecond,
    required this.resumed,
    required this.stage,
  });

  final int receivedBytes;
  final int totalBytes;
  final double bytesPerSecond;
  final bool resumed;
  final UpdateDownloadStage stage;

  double get fraction =>
      totalBytes > 0 ? (receivedBytes / totalBytes).clamp(0.0, 1.0) : 0.0;

  @override
  String toString() =>
      'UpdateDownloadProgress(stage=${stage.name}, received=$receivedBytes, '
      'total=$totalBytes, speed=${bytesPerSecond.toStringAsFixed(1)}B/s, '
      'resumed=$resumed)';
}

class UpdateDownloadCancelledException implements Exception {
  const UpdateDownloadCancelledException([this.message = '下载已取消']);

  final String message;

  @override
  String toString() => message;
}

/// 清单中的 `apkUrl` 格式无效或无法作为合法 http/https 地址下载时抛出。
class UpdateInvalidApkUrlException implements Exception {
  const UpdateInvalidApkUrlException(this.message, [this.rawUrl]);

  final String message;
  final String? rawUrl;

  @override
  String toString() => message;
}

class UpdateHttpStatusException implements Exception {
  const UpdateHttpStatusException(
    this.statusCode,
    this.uri, {
    this.attemptedUris = const <Uri>[],
  });

  final int statusCode;
  final Uri uri;

  /// 下载过程中实际尝试过的候选地址列表（404 兼容回退时记录全部尝试地址）。
  final List<Uri> attemptedUris;

  @override
  String toString() => 'HTTP $statusCode ($uri)';
}

class UpdateIntegrityException implements Exception {
  const UpdateIntegrityException(this.expected, this.actual);

  final String expected;
  final String actual;

  @override
  String toString() => '文件完整性验证失败: 期望 $expected，实际 $actual';
}

/// 将下载阶段抛出的异常映射为统一的错误分类，用于界面精确区分四类故障。
UpdateErrorCategory classifyUpdateDownloadError(Object error) {
  final causes = _errorChain(error).toList();
  if (_firstOfType<UpdateIntegrityException>(causes) != null) {
    return UpdateErrorCategory.integrityFailed;
  }
  if (_firstOfType<UpdateInvalidApkUrlException>(causes) != null) {
    return UpdateErrorCategory.invalidApkUrl;
  }
  final httpStatus = _firstOfType<UpdateHttpStatusException>(causes);
  if (httpStatus != null && httpStatus.statusCode == HttpStatus.notFound) {
    return UpdateErrorCategory.apkNotFound;
  }
  return UpdateErrorCategory.other;
}

Iterable<Object> _errorChain(Object error) sync* {
  final seen = Set<Object>.identity();
  Object? current = error;
  while (current != null && seen.add(current)) {
    yield current;
    current = switch (current) {
      NetworkException() => current.rawError,
      DioException() => current.error,
      _ => null,
    };
  }
}

T? _firstOfType<T extends Object>(Iterable<Object> causes) {
  for (final cause in causes) {
    if (cause is T) return cause;
  }
  return null;
}

String _formatApkNotFoundMessage(UpdateHttpStatusException error) {
  if (error.attemptedUris.length <= 1) {
    return '更新服务器上的安装包不存在 (HTTP 404)，请确认更新清单中的 apkUrl 与服务器上的 APK 文件名一致';
  }
  final triedRelease = error.attemptedUris.any(
    (candidate) => candidate.path.toLowerCase().contains('/releases/'),
  );
  if (triedRelease) {
    return '更新服务器上的安装包不存在 (HTTP 404)，已尝试兼容文件名与仓库 Release 地址仍未找到，请确认对应版本的 APK 已上传';
  }
  return '更新服务器上的安装包不存在 (HTTP 404)，已尝试兼容文件名仍未找到，请确认更新清单中的 apkUrl 与服务器文件一致';
}

String describeUpdateDownloadError(Object error, StackTrace stackTrace) {
  final causes = _errorChain(error).map((cause) => switch (cause) {
        DioException() => 'DioException(type=${cause.type.name}, '
            'status=${cause.response?.statusCode}, message=${cause.message})',
        UpdateHttpStatusException() =>
          'UpdateHttpStatusException(status=${cause.statusCode}, '
              'uri=${cause.uri})',
        _ => '${cause.runtimeType}: $cause',
      });
  final stack =
      error is NetworkException ? error.stackTrace ?? stackTrace : stackTrace;
  return '${causes.join(' -> ')} | stack=$stack';
}

String getUpdateDownloadErrorMessage(Object error) {
  final causes = _errorChain(error).toList();

  if (causes.any((cause) =>
      cause is UpdateDownloadCancelledException ||
      (cause is DioException && cause.type == DioExceptionType.cancel) ||
      (cause is NetworkException &&
          cause.type == NetworkExceptionType.cancel))) {
    return '下载已取消';
  }

  if (_firstOfType<UpdateIntegrityException>(causes) != null) {
    return '安装包 SHA256 校验失败，已自动删除损坏文件且不会安装，请检查更新源后重试';
  }

  if (_firstOfType<UpdateInvalidApkUrlException>(causes) != null) {
    return '更新清单中的安装包地址 (apkUrl) 无效，请检查 update.json 配置';
  }

  final fileError = _firstOfType<FileSystemException>(causes);
  if (fileError != null) {
    final code = fileError.osError?.errorCode;
    final windows = Platform.isWindows;
    if (windows ? code == 5 : code == 1 || code == 13) {
      return '无法写入更新文件，请检查临时目录权限';
    }
    if (windows ? code == 112 || code == 39 : code == 28) {
      return '磁盘空间不足';
    }
    return '更新文件读写失败，请稍后重试';
  }

  final httpStatus = _firstOfType<UpdateHttpStatusException>(causes);
  if (httpStatus != null) {
    return switch (httpStatus.statusCode) {
      404 => _formatApkNotFoundMessage(httpStatus),
      401 || 403 => '更新源拒绝访问 (HTTP ${httpStatus.statusCode})',
      >= 500 => '更新服务器异常 (HTTP ${httpStatus.statusCode})，请稍后重试',
      _ => '下载失败 (HTTP ${httpStatus.statusCode})',
    };
  }

  if (_firstOfType<TimeoutException>(causes) != null) {
    return '下载超时，请稍后重试';
  }

  final argumentError = _firstOfType<ArgumentError>(causes);
  if (argumentError != null) {
    final message = argumentError.message;
    if (message is String && message.trim().isNotEmpty) {
      return message.trim();
    }
    return '更新下载参数无效';
  }

  final networkType = _firstOfType<NetworkException>(causes)?.type;
  switch (networkType) {
    case NetworkExceptionType.connectionTimeout ||
          NetworkExceptionType.receiveTimeout ||
          NetworkExceptionType.sendTimeout:
      return '下载超时，请稍后重试';
    case NetworkExceptionType.badCertificate:
      return '安全证书验证失败';
    case NetworkExceptionType.connectionError ||
          NetworkExceptionType.badResponse:
      return '网络连接错误';
    default:
      if (causes.any(
          (cause) => cause is HandshakeException || cause is TlsException)) {
        return '安全连接建立失败，请检查证书或网络环境';
      }
      if (causes.any((cause) => cause is SocketException)) {
        return '网络连接失败，请检查网络或更新源地址';
      }
      if (causes.any((cause) => cause is HttpException)) {
        return '网络传输异常，请稍后重试';
      }
      return '下载失败';
  }
}

/// Removes stale `.apk` and `.part` files inside [updateDir], optionally
/// preserving [keepFileName] (and its matching `.part` file).
Future<void> cleanupStaleUpdateFiles(
  Directory updateDir, {
  String? keepFileName,
}) async {
  if (!await updateDir.exists()) {
    return;
  }

  final normalizedKeep = keepFileName == null || keepFileName.trim().isEmpty
      ? null
      : _basename(keepFileName.trim());
  final keepPartName =
      normalizedKeep == null ? null : '$normalizedKeep.part';

  try {
    await for (final entity in updateDir.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = _basename(entity.path);
      final lowerName = name.toLowerCase();
      if (!lowerName.endsWith('.apk') && !lowerName.endsWith('.part')) {
        continue;
      }
      if (normalizedKeep != null &&
          (name == normalizedKeep || name == keepPartName)) {
        continue;
      }
      try {
        await entity.delete();
      } catch (e) {
        KazumiLogger().w(
          'Update: failed to remove stale file ${entity.path}',
          error: e,
        );
      }
    }
  } catch (e) {
    KazumiLogger().w(
      'Update: failed to scan stale update files in ${updateDir.path}',
      error: e,
    );
  }
}

/// Downloads an update package with HTTP Range resume support, real-time speed
/// and progress reporting, cancellation, and mandatory SHA256 verification.
///
/// 当主下载地址返回 HTTP 404 时，会按顺序尝试 [fallbackUrls] 以及文件名 `+` → `.`
/// 兼容地址（不影响既有自建源的首选直连路径）；下载完成后仍强制执行流式 SHA256 校验。
Future<String> downloadUpdateFile({
  required String url,
  required String filePath,
  required String expectedHash,
  required CancelToken cancelToken,
  Iterable<String> fallbackUrls = const <String>[],
  ProgressCallback? onReceiveProgress,
  void Function(UpdateDownloadProgress progress)? onProgress,
  int? expectedFileSize,
  Duration connectTimeout = const Duration(seconds: 15),
  Duration idleTimeout = const Duration(seconds: 45),
  HttpClient Function(Uri uri)? httpClientFactory,
}) async {
  final hash = _normalizeExpectedSha256(expectedHash);
  if (hash == null) {
    throw ArgumentError('更新缺少有效的 SHA256 校验值');
  }

  final uri = Uri.tryParse(url.trim());
  if (uri == null ||
      !uri.hasScheme ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    throw UpdateInvalidApkUrlException('更新清单中的安装包地址 (apkUrl) 无效', url);
  }

  final candidateUris = <Uri>[uri];
  final seenUris = <String>{uri.toString()};

  void addCandidate(Uri? candidate) {
    if (candidate == null ||
        !candidate.hasScheme ||
        (candidate.scheme != 'http' && candidate.scheme != 'https') ||
        candidate.host.isEmpty) {
      return;
    }
    if (seenUris.add(candidate.toString())) {
      candidateUris.add(candidate);
    }
  }

  for (final rawFallback in fallbackUrls) {
    addCandidate(Uri.tryParse(rawFallback.trim()));
  }
  addCandidate(buildSanitizedPlusApkUri(uri));

  void checkCancelled() {
    if (cancelToken.isCancelled) {
      throw const UpdateDownloadCancelledException();
    }
  }

  void emitProgress(UpdateDownloadProgress progress) {
    if (cancelToken.isCancelled) return;
    onProgress?.call(progress);
  }

  checkCancelled();

  final file = File(filePath);
  await file.parent.create(recursive: true);
  checkCancelled();

  // 1. Reuse already-downloaded file if its SHA256 matches.
  if (await file.exists()) {
    int cachedSize = 0;
    try {
      cachedSize = await file.length();
    } catch (_) {}
    emitProgress(UpdateDownloadProgress(
      receivedBytes: cachedSize,
      totalBytes: cachedSize > 0 ? cachedSize : (expectedFileSize ?? -1),
      bytesPerSecond: 0,
      resumed: false,
      stage: UpdateDownloadStage.verifying,
    ));

    String? localHash;
    try {
      localHash = await calculateFileHash(file);
    } catch (e) {
      KazumiLogger().w('Update: cached file verification failed', error: e);
    }
    checkCancelled();

    if (localHash == hash) {
      final total = await file.length();
      await _deleteIfExists(File('$filePath.part'));
      emitProgress(UpdateDownloadProgress(
        receivedBytes: total,
        totalBytes: total,
        bytesPerSecond: 0,
        resumed: false,
        stage: UpdateDownloadStage.completed,
      ));
      if (!cancelToken.isCancelled) {
        onReceiveProgress?.call(total, total);
      }
      return filePath;
    }

    await file.delete();
  }

  checkCancelled();

  // 2. Inspect resumable partial file.
  final partialFile = File('$filePath.part');
  var existingBytes =
      await partialFile.exists() ? await partialFile.length() : 0;

  if (expectedFileSize != null &&
      expectedFileSize > 0 &&
      existingBytes > expectedFileSize) {
    KazumiLogger().w(
      'Update: partial file oversized ($existingBytes > $expectedFileSize), '
      'deleting and restarting',
    );
    await _deleteIfExists(partialFile);
    existingBytes = 0;
  }

  var resumed = false;
  var totalBytes = expectedFileSize != null && expectedFileSize > 0
      ? expectedFileSize
      : -1;

  // Skip HTTP transfer if partial file already matches expected size;
  // mandatory SHA256 verification below will validate or purge it.
  final skipTransfer = expectedFileSize != null &&
      expectedFileSize > 0 &&
      existingBytes == expectedFileSize;

  if (skipTransfer) {
    resumed = true;
  } else {
    final attemptedUris = <Uri>[];
    for (var i = 0; i < candidateUris.length; i++) {
      final candidateUri = candidateUris[i];
      attemptedUris.add(candidateUri);
      // 每次切换候选地址前重新读取 .part 大小，避免上一候选触发 416 删除 .part 后携带过期的 Range 偏移。
      final currentExistingBytes =
          await partialFile.exists() ? await partialFile.length() : 0;
      try {
        final transferResult = await _downloadPartialFile(
          uri: candidateUri,
          partialFile: partialFile,
          initialExistingBytes: currentExistingBytes,
          expectedFileSize: expectedFileSize,
          cancelToken: cancelToken,
          connectTimeout: connectTimeout,
          idleTimeout: idleTimeout,
          httpClientFactory: httpClientFactory,
          onReceiveProgress: onReceiveProgress,
          emitProgress: emitProgress,
        );
        resumed = transferResult.resumed;
        totalBytes = transferResult.totalBytes;
        break;
      } on UpdateHttpStatusException catch (e) {
        if (e.statusCode == HttpStatus.notFound &&
            i + 1 < candidateUris.length) {
          KazumiLogger().w(
            'Update: APK HTTP 404 at $candidateUri, trying fallback '
            '${candidateUris[i + 1]}',
          );
          continue;
        }
        if (e.statusCode == HttpStatus.notFound) {
          throw UpdateHttpStatusException(
            HttpStatus.notFound,
            uri,
            attemptedUris: List<Uri>.unmodifiable(attemptedUris),
          );
        }
        rethrow;
      }
    }
  }

  checkCancelled();

  // 3. Mandatory SHA256 verification before promoting partial file.
  final finalBytes = await partialFile.length();
  final verifyTotal =
      totalBytes > 0 ? totalBytes : (finalBytes > 0 ? finalBytes : -1);
  emitProgress(UpdateDownloadProgress(
    receivedBytes: finalBytes,
    totalBytes: verifyTotal,
    bytesPerSecond: 0,
    resumed: resumed,
    stage: UpdateDownloadStage.verifying,
  ));

  final downloadedHash = await calculateFileHash(partialFile);
  checkCancelled();

  if (downloadedHash != hash) {
    await _deleteIfExists(partialFile);
    await _deleteIfExists(file);
    throw UpdateIntegrityException(hash, downloadedHash);
  }

  if (await file.exists()) {
    await file.delete();
  }
  await partialFile.rename(filePath);

  emitProgress(UpdateDownloadProgress(
    receivedBytes: finalBytes,
    totalBytes: finalBytes,
    bytesPerSecond: 0,
    resumed: resumed,
    stage: UpdateDownloadStage.completed,
  ));
  if (!cancelToken.isCancelled) {
    onReceiveProgress?.call(finalBytes, finalBytes > 0 ? finalBytes : 1);
  }

  return filePath;
}

class _TransferResult {
  const _TransferResult({
    required this.resumed,
    required this.totalBytes,
  });

  final bool resumed;
  final int totalBytes;
}

Future<_TransferResult> _downloadPartialFile({
  required Uri uri,
  required File partialFile,
  required int initialExistingBytes,
  required int? expectedFileSize,
  required CancelToken cancelToken,
  required Duration connectTimeout,
  required Duration idleTimeout,
  required HttpClient Function(Uri uri)? httpClientFactory,
  required ProgressCallback? onReceiveProgress,
  required void Function(UpdateDownloadProgress progress) emitProgress,
}) async {
  void checkCancelled() {
    if (cancelToken.isCancelled) {
      throw const UpdateDownloadCancelledException();
    }
  }

  final clientFactory = httpClientFactory ??
      (Uri target) => createUpdateHttpClient(
            target,
            connectionTimeout: connectTimeout,
          );
  final httpClient = clientFactory(uri);
  httpClient.autoUncompress = false;

  var forceCloseClient = false;
  var clientClosed = false;
  var transferFinished = false;
  HttpClientRequest? activeRequest;
  final cancelSignal = Completer<void>();

  void abortForCancel() {
    if (transferFinished) return;
    forceCloseClient = true;
    try {
      activeRequest?.abort();
    } catch (_) {}
    if (!clientClosed) {
      clientClosed = true;
      try {
        httpClient.close(force: true);
      } catch (_) {}
    }
    if (!cancelSignal.isCompleted) {
      cancelSignal.complete();
    }
  }

  unawaited(cancelToken.whenCancel.then<void>(
    (_) => abortForCancel(),
    onError: (Object _) => abortForCancel(),
  ));

  var existingBytes = initialExistingBytes;
  var retriedFromZero = false;

  try {
    while (true) {
      checkCancelled();

      final request = await _awaitWithCancel<HttpClientRequest>(
        httpClient.getUrl(uri).timeout(connectTimeout),
        cancelToken,
        cancelSignal.future,
        onLateValue: (req) {
          try {
            req.abort();
          } catch (_) {}
        },
      );
      activeRequest = request;

      request.headers.set(HttpHeaders.userAgentHeader, getRandomUA());
      if (existingBytes > 0) {
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=$existingBytes-');
      }

      final response = await _awaitWithCancel<HttpClientResponse>(
        request.close().timeout(idleTimeout),
        cancelToken,
        cancelSignal.future,
        onLateValue: (res) {
          unawaited(_discardResponse(res));
        },
      );
      activeRequest = null;

      checkCancelled();

      final statusCode = response.statusCode;

      if (statusCode == HttpStatus.requestedRangeNotSatisfiable &&
          existingBytes > 0 &&
          !retriedFromZero) {
        await _discardResponse(response);
        await _deleteIfExists(partialFile);
        existingBytes = 0;
        retriedFromZero = true;
        continue;
      }

      late final FileMode fileMode;
      late final bool resumed;
      late int receivedBytes;
      late final int totalBytes;

      if (statusCode == HttpStatus.partialContent) {
        final contentRangeHeader =
            response.headers.value(HttpHeaders.contentRangeHeader);
        final hasContentRange =
            contentRangeHeader != null && contentRangeHeader.trim().isNotEmpty;
        final parsedRange =
            hasContentRange ? _parseContentRange(contentRangeHeader) : null;

        if (hasContentRange &&
            (parsedRange == null || parsedRange.start != existingBytes)) {
          await _discardResponse(response);
          if (existingBytes > 0 && !retriedFromZero) {
            await _deleteIfExists(partialFile);
            existingBytes = 0;
            retriedFromZero = true;
            continue;
          }
          throw UpdateHttpStatusException(statusCode, uri);
        }

        if (parsedRange?.total != null && parsedRange!.total! > 0) {
          totalBytes = parsedRange.total!;
        } else if (response.contentLength > 0) {
          totalBytes = existingBytes + response.contentLength;
        } else {
          totalBytes = expectedFileSize ?? -1;
        }

        resumed = existingBytes > 0;
        fileMode = resumed ? FileMode.append : FileMode.write;
        receivedBytes = existingBytes;
      } else if (statusCode == HttpStatus.ok) {
        fileMode = FileMode.write;
        resumed = false;
        receivedBytes = 0;
        totalBytes = response.contentLength > 0
            ? response.contentLength
            : (expectedFileSize ?? -1);
      } else {
        await _discardResponse(response);
        throw UpdateHttpStatusException(statusCode, uri);
      }

      checkCancelled();

      final speedTracker = _RollingSpeedTracker();
      final stopwatch = Stopwatch()..start();
      var emittedFirstChunk = false;
      var lastEmitUs = 0;
      var lastEmittedBytes = -1;

      void reportDownloading(double bytesPerSecond) {
        lastEmittedBytes = receivedBytes;
        emitProgress(UpdateDownloadProgress(
          receivedBytes: receivedBytes,
          totalBytes: totalBytes,
          bytesPerSecond: bytesPerSecond,
          resumed: resumed,
          stage: UpdateDownloadStage.downloading,
        ));
        if (!cancelToken.isCancelled) {
          onReceiveProgress?.call(receivedBytes, totalBytes);
        }
      }

      IOSink? sink;
      Object? transferError;
      try {
        sink = partialFile.openWrite(mode: fileMode);
        await _pipeResponseToSink(
          response: response,
          sink: sink,
          idleTimeout: idleTimeout,
          cancelToken: cancelToken,
          cancelSignal: cancelSignal.future,
          onChunkWritten: (chunkLength) {
            receivedBytes += chunkLength;
            final nowUs = stopwatch.elapsedMicroseconds;
            final speed = speedTracker.addSample(nowUs, chunkLength);
            if (!emittedFirstChunk ||
                nowUs - lastEmitUs >= _progressThrottleMicros) {
              emittedFirstChunk = true;
              lastEmitUs = nowUs;
              reportDownloading(speed);
            }
          },
        );
      } catch (e) {
        transferError = e;
        rethrow;
      } finally {
        if (sink != null) {
          Object? closeError;
          try {
            await sink.flush();
          } catch (e) {
            closeError ??= e;
          }
          try {
            await sink.close();
          } catch (e) {
            closeError ??= e;
          }
          if (transferError == null && closeError != null) {
            throw closeError;
          }
        }
      }

      if (!cancelToken.isCancelled && receivedBytes != lastEmittedBytes) {
        final finalSpeed = speedTracker.currentSpeed(
          stopwatch.elapsedMicroseconds,
        );
        reportDownloading(finalSpeed);
      }

      return _TransferResult(
        resumed: resumed,
        totalBytes: totalBytes,
      );
    }
  } catch (e) {
    forceCloseClient = true;
    if (cancelToken.isCancelled && e is! UpdateDownloadCancelledException) {
      throw const UpdateDownloadCancelledException();
    }
    rethrow;
  } finally {
    transferFinished = true;
    activeRequest = null;
    if (!clientClosed) {
      clientClosed = true;
      try {
        httpClient.close(force: forceCloseClient);
      } catch (_) {}
    }
  }
}

Future<void> _pipeResponseToSink({
  required HttpClientResponse response,
  required IOSink sink,
  required Duration idleTimeout,
  required CancelToken cancelToken,
  required Future<void> cancelSignal,
  required void Function(int chunkLength) onChunkWritten,
}) async {
  final completer = Completer<void>();
  StreamSubscription<List<int>>? subscription;
  Timer? idleTimer;
  Future<void> pendingFlush = Future<void>.value();
  var unflushedBytes = 0;
  var finished = false;

  void completeSuccess() {
    if (finished) return;
    finished = true;
    idleTimer?.cancel();
    if (!completer.isCompleted) {
      completer.complete();
    }
  }

  void completeError(Object error, [StackTrace? stackTrace]) {
    if (finished) return;
    finished = true;
    idleTimer?.cancel();
    if (!completer.isCompleted) {
      completer.completeError(error, stackTrace);
    }
  }

  void cancelSubscriptionQuietly() {
    final sub = subscription;
    if (sub != null) {
      unawaited(sub.cancel().catchError((Object _) {}));
    }
  }

  void resetIdleTimer() {
    idleTimer?.cancel();
    idleTimer = Timer(idleTimeout, () {
      completeError(TimeoutException('下载数据接收超时', idleTimeout));
      cancelSubscriptionQuietly();
    });
  }

  unawaited(sink.done.then<void>(
    (_) {},
    onError: (Object error, StackTrace stackTrace) {
      completeError(error, stackTrace);
      cancelSubscriptionQuietly();
    },
  ));

  unawaited(cancelSignal.then<void>((_) {
    completeError(const UpdateDownloadCancelledException());
    cancelSubscriptionQuietly();
  }));

  if (cancelToken.isCancelled) {
    completeError(const UpdateDownloadCancelledException());
  } else {
    resetIdleTimer();
    subscription = response.listen(
      (chunk) {
        if (finished) return;
        if (cancelToken.isCancelled) {
          completeError(const UpdateDownloadCancelledException());
          cancelSubscriptionQuietly();
          return;
        }
        resetIdleTimer();
        if (chunk.isEmpty) return;

        try {
          sink.add(chunk);
        } catch (e, stackTrace) {
          completeError(e, stackTrace);
          cancelSubscriptionQuietly();
          return;
        }

        onChunkWritten(chunk.length);
        unflushedBytes += chunk.length;
        if (unflushedBytes >= _flushThresholdBytes) {
          unflushedBytes = 0;
          subscription?.pause();
          idleTimer?.cancel();
          pendingFlush = sink.flush().then(
            (_) {
              if (!finished) {
                resetIdleTimer();
                subscription?.resume();
              }
            },
            onError: (Object error, StackTrace stackTrace) {
              completeError(error, stackTrace);
              cancelSubscriptionQuietly();
            },
          );
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (cancelToken.isCancelled) {
          completeError(const UpdateDownloadCancelledException());
        } else {
          completeError(error, stackTrace);
        }
      },
      onDone: completeSuccess,
      cancelOnError: true,
    );
  }

  try {
    await completer.future;
  } finally {
    finished = true;
    idleTimer?.cancel();
    final sub = subscription;
    subscription = null;
    if (sub != null) {
      try {
        await sub.cancel();
      } catch (_) {}
    }
    try {
      await pendingFlush;
    } catch (_) {}
  }
}

Future<T> _awaitWithCancel<T>(
  Future<T> future,
  CancelToken cancelToken,
  Future<void> cancelSignal, {
  void Function(T value)? onLateValue,
}) {
  if (cancelToken.isCancelled) {
    unawaited(future.then<void>(
      (value) => onLateValue?.call(value),
      onError: (Object _) {},
    ));
    return Future<T>.error(const UpdateDownloadCancelledException());
  }

  final completer = Completer<T>();

  future.then(
    (value) {
      if (!completer.isCompleted) {
        completer.complete(value);
      } else {
        onLateValue?.call(value);
      }
    },
    onError: (Object error, StackTrace stackTrace) {
      if (!completer.isCompleted) {
        if (cancelToken.isCancelled) {
          completer.completeError(const UpdateDownloadCancelledException());
        } else {
          completer.completeError(error, stackTrace);
        }
      }
    },
  );

  cancelSignal.then((_) {
    if (!completer.isCompleted) {
      completer.completeError(const UpdateDownloadCancelledException());
    }
  });

  return completer.future;
}

Future<void> _discardResponse(HttpClientResponse response) async {
  try {
    final sub = response.listen((_) {}, onError: (Object _) {});
    await sub.cancel();
  } catch (_) {}
}

Future<void> _deleteIfExists(File file) async {
  try {
    if (await file.exists()) {
      await file.delete();
    }
  } catch (e) {
    KazumiLogger().w('Update: failed to delete ${file.path}', error: e);
  }
}

String? _normalizeExpectedSha256(String raw) {
  var hash = raw.trim().toLowerCase();
  if (hash.startsWith('sha256:')) {
    hash = hash.substring(7).trim();
  }
  return _sha256Pattern.hasMatch(hash) ? hash : null;
}

String _basename(String path) {
  final index = path.lastIndexOf(RegExp(r'[/\\]'));
  return index == -1 ? path : path.substring(index + 1);
}

class _ParsedContentRange {
  const _ParsedContentRange({
    required this.start,
    required this.end,
    required this.total,
  });

  final int start;
  final int end;
  final int? total;
}

_ParsedContentRange? _parseContentRange(String header) {
  final match = _contentRangePattern.firstMatch(header.trim());
  if (match == null) return null;

  final start = int.tryParse(match.group(1)!);
  final end = int.tryParse(match.group(2)!);
  final totalRaw = match.group(3)!;
  final total = totalRaw == '*' ? null : int.tryParse(totalRaw);
  if (start == null || end == null || end < start) {
    return null;
  }
  if (totalRaw != '*' && (total == null || end >= total)) {
    return null;
  }
  return _ParsedContentRange(start: start, end: end, total: total);
}

class _RollingSpeedTracker {
  final Queue<(int timeUs, int bytes)> _samples = Queue<(int, int)>();
  int _rollingBytes = 0;

  double addSample(int nowUs, int bytes) {
    if (bytes > 0) {
      _samples.addLast((nowUs, bytes));
      _rollingBytes += bytes;
    }
    return currentSpeed(nowUs);
  }

  double currentSpeed(int nowUs) {
    final cutoff = nowUs - _speedWindowMicros;
    while (_samples.isNotEmpty && _samples.first.$1 <= cutoff) {
      _rollingBytes -= _samples.removeFirst().$2;
    }
    if (_rollingBytes <= 0) {
      return 0;
    }
    final windowUs = nowUs >= _speedWindowMicros
        ? _speedWindowMicros
        : math.max(nowUs, 1000);
    return _rollingBytes / (windowUs / 1000000.0);
  }
}
