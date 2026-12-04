import 'package:kazumi/services/logging/logger.dart';
import 'package:media_kit/media_kit.dart';

/// MPV-side playback counters read on demand from the currently attached
/// player.
///
/// Values are `null` when the property is unavailable, not numeric, or no
/// player is attached — the diagnostics UI renders `N/A` for those.
class MpvPlaybackMetrics {
  const MpvPlaybackMetrics({
    this.frameDropCount,
    this.decoderFrameDropCount,
    this.mistimedFrameCount,
    this.demuxerCacheDuration,
    this.playerAttached = false,
  });

  /// No player and therefore nothing to report.
  static const MpvPlaybackMetrics unknown = MpvPlaybackMetrics();

  /// `frame-drop-count`: frames dropped after decoding (render/output).
  final int? frameDropCount;

  /// `decoder-frame-drop-count`: frames dropped by the decoder (too slow).
  final int? decoderFrameDropCount;

  /// `mistimed-frame-count`: frames delivered at the wrong presentation time.
  final int? mistimedFrameCount;

  /// `demuxer-cache-duration` in seconds: buffered media ahead of the clock.
  final double? demuxerCacheDuration;

  /// Whether a player was attached at read time.
  final bool playerAttached;

  bool get hasValues =>
      frameDropCount != null ||
      decoderFrameDropCount != null ||
      mistimedFrameCount != null ||
      demuxerCacheDuration != null;

  @override
  String toString() =>
      'MpvPlaybackMetrics(fd: $frameDropCount, '
      'dfd: $decoderFrameDropCount, mistimed: $mistimedFrameCount, '
      'cache: $demuxerCacheDuration)';
}

/// Reads one mpv property by name. Implementations throw when the property is
/// missing; [MpvPlaybackMetricsReader] turns that into `null`.
typedef MpvPropertyFetcher = Future<String?> Function(String name);

/// Parses an integer-valued mpv property.
///
/// mpv answers some properties with `no`, `yes`, `unavailable` or an empty
/// string; those become `null`. Float-encoded integers (`12.0`) are accepted.
int? parseMpvInt(String? raw) {
  if (raw == null) {
    return null;
  }
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return null;
  }
  final direct = int.tryParse(trimmed);
  if (direct != null) {
    return direct < 0 ? null : direct;
  }
  final asDouble = double.tryParse(trimmed);
  if (asDouble == null || !asDouble.isFinite || asDouble < 0) {
    return null;
  }
  return asDouble.round();
}

/// Parses a floating point mpv property (e.g. `demuxer-cache-duration`).
double? parseMpvDouble(String? raw) {
  if (raw == null) {
    return null;
  }
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return null;
  }
  final value = double.tryParse(trimmed);
  if (value == null || !value.isFinite || value < 0) {
    return null;
  }
  return value;
}

/// The player the app is currently playing with.
///
/// `PlayerPlaybackController` owns the lifecycle and republishes it here so
/// surfaces outside the player route (such as the playback diagnostics page)
/// can read mpv counters without holding a reference to the controller.
class ActivePlayerRegistry {
  ActivePlayerRegistry._();

  static Player? _current;

  static Player? get current => _current;

  static void attach(Player player) {
    _current = player;
  }

  static void detach(Player player) {
    if (identical(_current, player)) {
      _current = null;
    }
  }
}

/// Reads mpv playback counters from the active player.
///
/// Every property read is individually guarded: a native player that is not
/// initialised yet, a renderer without the property, or a closed player all
/// yield `null` for that field instead of throwing.
class MpvPlaybackMetricsReader {
  const MpvPlaybackMetricsReader({
    Player? Function()? playerResolver,
    MpvPropertyFetcher? propertyFetcher,
  }) : _playerResolver = playerResolver,
       _propertyFetcher = propertyFetcher;

  final Player? Function()? _playerResolver;

  /// Injectable property source; used directly when provided (tests, and any
  /// caller that already holds a `NativePlayer`).
  final MpvPropertyFetcher? _propertyFetcher;

  static const String frameDropCountProperty = 'frame-drop-count';
  static const String decoderFrameDropCountProperty =
      'decoder-frame-drop-count';
  static const String mistimedFrameCountProperty = 'mistimed-frame-count';
  static const String demuxerCacheDurationProperty = 'demuxer-cache-duration';

  Future<MpvPlaybackMetrics> read() async {
    final injected = _propertyFetcher;
    if (injected != null) {
      return _collect(injected, playerAttached: true);
    }
    final player = (_playerResolver ?? () => ActivePlayerRegistry.current)();
    if (player == null) {
      return MpvPlaybackMetrics.unknown;
    }
    PlatformPlayer? platform;
    try {
      platform = player.platform;
    } catch (e) {
      KazumiLogger().i('MpvPlaybackMetrics: player platform unavailable ($e)');
      return const MpvPlaybackMetrics(playerAttached: true);
    }
    final native = platform;
    if (native is! NativePlayer) {
      return const MpvPlaybackMetrics(playerAttached: true);
    }
    return _collect((name) => native.getProperty(name), playerAttached: true);
  }

  Future<MpvPlaybackMetrics> _collect(
    MpvPropertyFetcher fetcher, {
    required bool playerAttached,
  }) async {
    final results = await Future.wait<String?>([
      _safeRead(fetcher, frameDropCountProperty),
      _safeRead(fetcher, decoderFrameDropCountProperty),
      _safeRead(fetcher, mistimedFrameCountProperty),
      _safeRead(fetcher, demuxerCacheDurationProperty),
    ]);
    return MpvPlaybackMetrics(
      frameDropCount: parseMpvInt(results[0]),
      decoderFrameDropCount: parseMpvInt(results[1]),
      mistimedFrameCount: parseMpvInt(results[2]),
      demuxerCacheDuration: parseMpvDouble(results[3]),
      playerAttached: playerAttached,
    );
  }

  Future<String?> _safeRead(MpvPropertyFetcher fetcher, String name) async {
    try {
      return await fetcher(name);
    } catch (e) {
      // Property missing on this renderer, player still initialising, or the
      // player was disposed between the checks above.
      KazumiLogger().i('MpvPlaybackMetrics: $name unavailable ($e)');
      return null;
    }
  }
}
