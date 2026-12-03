import 'dart:async';
import 'dart:collection';

/// Serialized sliding-window rate limiter for NeoSekai API requests.
///
/// Enforces at most [maxRequestsPerWindow] acquisitions within any sliding
/// [window] interval (default: 5 requests per second), even when many callers
/// invoke [acquire] or [run] concurrently.
class NeoSekaiRateLimiter {
  NeoSekaiRateLimiter({
    this.maxRequestsPerWindow = 5,
    this.window = const Duration(seconds: 1),
    DateTime Function()? now,
    Future<void> Function(Duration duration)? wait,
  })  : assert(maxRequestsPerWindow > 0, 'maxRequestsPerWindow must be > 0'),
        assert(window > Duration.zero, 'window must be > Duration.zero'),
        _now = now ?? DateTime.now,
        _wait = wait ?? Future<void>.delayed;

  final int maxRequestsPerWindow;
  final Duration window;
  final DateTime Function() _now;
  final Future<void> Function(Duration duration) _wait;

  final Queue<DateTime> _timestamps = Queue<DateTime>();
  Future<void> _tail = Future<void>.value();

  /// Waits until a request slot is available under the sliding window limit
  /// and reserves it atomically in FIFO order.
  Future<void> acquire() {
    final previous = _tail;
    final completer = Completer<void>();
    _tail = completer.future;
    return _acquireAfter(previous, completer);
  }

  Future<void> _acquireAfter(
    Future<void> previous,
    Completer<void> completer,
  ) async {
    try {
      await previous;
      await _acquireSlot();
    } finally {
      if (!completer.isCompleted) {
        completer.complete();
      }
    }
  }

  Future<void> _acquireSlot() async {
    while (true) {
      final current = _now();
      final cutoff = current.subtract(window);
      while (_timestamps.isNotEmpty && !_timestamps.first.isAfter(cutoff)) {
        _timestamps.removeFirst();
      }

      if (_timestamps.length < maxRequestsPerWindow) {
        _timestamps.addLast(current);
        return;
      }

      final earliestNext = _timestamps.first.add(window);
      final waitDuration = earliestNext.difference(current);
      if (waitDuration > Duration.zero) {
        await _wait(waitDuration);
      } else {
        _timestamps.removeFirst();
      }
    }
  }

  /// Acquires a rate-limit slot and then executes [action].
  Future<T> run<T>(Future<T> Function() action) async {
    await acquire();
    return action();
  }

  /// Clears all recorded request timestamps from the sliding window.
  void reset() {
    _timestamps.clear();
  }
}
