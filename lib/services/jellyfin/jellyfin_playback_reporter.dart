import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kazumi/modules/jellyfin/jellyfin_models.dart';
import 'package:kazumi/services/jellyfin/jellyfin_exception.dart';
import 'package:kazumi/services/jellyfin/jellyfin_service.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/async_serial_queue.dart';

class JellyfinPlaybackReporter {
  JellyfinPlaybackReporter(this._service);

  final JellyfinService _service;
  final AsyncSerialQueue _queue = AsyncSerialQueue();

  final ValueNotifier<int> progressRevision = ValueNotifier<int>(0);

  JellyfinPlaybackSession? _activeSession;
  final Set<String> _stoppedSessionIds = <String>{};
  bool _hasStoppedCurrentSession = false;
  bool _disposed = false;

  JellyfinPlaybackSession? get activeSession => _activeSession;

  void startSession(
    JellyfinPlaybackSession session, {
    required Duration position,
    bool isPaused = false,
  }) {
    _activeSession = session;
    _hasStoppedCurrentSession = false;
    _stoppedSessionIds.remove(session.playSessionId);

    if (_isPrivateModeEnabled) {
      return;
    }

    final positionTicks = durationToJellyfinTicks(position);
    unawaited(
      _queue.run(() async {
        try {
          await _service.reportPlaybackStart(
            session: session,
            positionTicks: positionTicks,
            isPaused: isPaused,
          );
        } catch (e) {
          KazumiLogger().w(
            'Jellyfin: 上报播放开始失败 | ${_safeErrorSummary(e)}',
          );
        }
      }),
    );
  }

  void reportProgress({
    required Duration position,
    required bool isPaused,
    bool isMuted = false,
    String eventName = 'TimeUpdate',
  }) {
    final session = _activeSession;
    if (session == null ||
        _hasStoppedCurrentSession ||
        _stoppedSessionIds.contains(session.playSessionId) ||
        _isPrivateModeEnabled) {
      return;
    }

    final positionTicks = durationToJellyfinTicks(position);
    unawaited(
      _queue.run(() async {
        try {
          await _service.reportPlaybackProgress(
            session: session,
            positionTicks: positionTicks,
            isPaused: isPaused,
            isMuted: isMuted,
            eventName: eventName,
          );
        } catch (e) {
          KazumiLogger().w(
            'Jellyfin: 上报播放进度失败 | ${_safeErrorSummary(e)}',
          );
        }
      }),
    );
  }

  void stopSession({required Duration position}) {
    final session = _activeSession;
    if (session == null ||
        _hasStoppedCurrentSession ||
        _stoppedSessionIds.contains(session.playSessionId)) {
      return;
    }

    _hasStoppedCurrentSession = true;
    _rememberStoppedSession(session.playSessionId);
    _activeSession = null;

    if (_isPrivateModeEnabled) {
      return;
    }

    final positionTicks = durationToJellyfinTicks(position);
    unawaited(
      _queue.run(() async {
        try {
          await _service.reportPlaybackStopped(
            session: session,
            positionTicks: positionTicks,
          );
        } catch (e) {
          KazumiLogger().w(
            'Jellyfin: 上报播放停止失败 | ${_safeErrorSummary(e)}',
          );
        } finally {
          if (!_disposed) {
            progressRevision.value++;
          }
        }
      }),
    );
  }

  void clearSession({String? playSessionId}) {
    if (playSessionId != null &&
        _activeSession?.playSessionId != playSessionId) {
      return;
    }
    _activeSession = null;
    _hasStoppedCurrentSession = false;
  }

  void dispose() {
    _disposed = true;
    _activeSession = null;
    progressRevision.dispose();
  }

  bool get _isPrivateModeEnabled =>
      GStorage.getSetting(SettingsKeys.privateMode);

  void _rememberStoppedSession(String playSessionId) {
    if (_stoppedSessionIds.length >= 64) {
      _stoppedSessionIds.clear();
    }
    _stoppedSessionIds.add(playSessionId);
  }

  static String _safeErrorSummary(Object error) {
    if (error is JellyfinException) {
      return '${error.kind.name}(status=${error.statusCode}): ${error.message}';
    }
    return error.runtimeType.toString();
  }
}
