import 'dart:convert';
import 'dart:isolate';

/// JSON text longer than this (in UTF-16 code units) is decoded on a
/// background isolate instead of the main isolate.
///
/// Threshold rationale: dio's [BackgroundTransformer] uses the same
/// `50 * 1024` cut-off with the note that "50 KB of data should take 2-3 ms to
/// parse on a Moto G4, and about 400 μs on a Pixel 4". That 2-3 ms is a
/// one-off cost nobody notices at boot, but this project runs these decodes on
/// every search / chapter / snapshot path while the UI is animating, so the
/// budget is doubled to 64 KB: below it the isolate spawn + copy (~1-2 ms on
/// low-end devices) would cost more than the parse itself, above it the parse
/// dominates and has to leave the main isolate.
///
/// Only a response that is *actually* parsed on the main isolate needs to go
/// through here. Dio's default transformer already offloads `ResponseType.json`
/// bodies above 50 KB to a background isolate, so callers that receive an
/// already-decoded `Map`/`List` (or a body decoded by that transformer) must not
/// route the value through this pool — send the raw [String] only.
const int kJsonIsolateThreshold = 64 * 1024;

/// Decodes one JSON [source] string, possibly off the main isolate.
///
/// Injected in tests so a fake runner can count offloads without spawning a
/// real isolate.
typedef JsonIsolateRunner = Future<dynamic> Function(String source);

/// Decodes JSON on the main isolate for small payloads and on a background
/// isolate for large ones, preserving `jsonDecode`'s own error type.
class JsonDecodePool {
  JsonDecodePool({
    this.thresholdBytes = kJsonIsolateThreshold,
    JsonIsolateRunner? isolateRunner,
  }) : _isolateRunner = isolateRunner ?? _runInIsolate;

  /// Decode threshold in UTF-16 code units (see [kJsonIsolateThreshold]).
  final int thresholdBytes;

  final JsonIsolateRunner _isolateRunner;

  /// Decodes [body], returning the same value [jsonDecode] would.
  ///
  /// Bodies of [thresholdBytes] or fewer UTF-16 code units are decoded inline
  /// on the main isolate (the boundary belongs to the cheap side); anything
  /// longer is handed to [JsonIsolateRunner]. Failures surface as the original
  /// [FormatException] from `jsonDecode`, never as a wrapper type, so callers
  /// keep mapping them exactly as before.
  Future<dynamic> decode(String body) {
    if (body.length <= thresholdBytes) {
      // Future.sync turns a synchronous throw into a failed future while
      // keeping the original error object, so every caller sees one shape.
      return Future<dynamic>.sync(() => jsonDecode(body));
    }
    return _isolateRunner(body);
  }
}

/// Top-level entry point so the isolate closure captures only [source].
Future<dynamic> _runInIsolate(String source) {
  return Isolate.run(() => jsonDecode(source));
}

final JsonDecodePool _defaultPool = JsonDecodePool();

/// The shared pool used by business code.
JsonDecodePool get defaultJsonDecodePool => _defaultPool;

/// Decodes [body] through [pool] (the shared pool by default).
///
/// Drop-in replacement for `jsonDecode(body)` on large network/file payloads:
/// same return value, same [FormatException] on invalid input.
Future<dynamic> decodeJsonAdaptive(String body, {JsonDecodePool? pool}) {
  return (pool ?? _defaultPool).decode(body);
}
