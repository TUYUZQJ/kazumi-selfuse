import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/services/perf/mpv_playback_metrics.dart';

void main() {
  group('parseMpvInt', () {
    test('accepts integer text with padding', () {
      expect(parseMpvInt('12'), 12);
      expect(parseMpvInt('  7 '), 7);
      expect(parseMpvInt('0'), 0);
      expect(parseMpvInt('1234567'), 1234567);
    });

    test('accepts float-encoded integers', () {
      expect(parseMpvInt('12.0'), 12);
      expect(parseMpvInt('12.6'), 13);
    });

    test('rejects non-numeric and unavailable markers', () {
      expect(parseMpvInt(null), isNull);
      expect(parseMpvInt(''), isNull);
      expect(parseMpvInt('   '), isNull);
      expect(parseMpvInt('no'), isNull);
      expect(parseMpvInt('yes'), isNull);
      expect(parseMpvInt('unavailable'), isNull);
      expect(parseMpvInt('1.2.3'), isNull);
    });

    test('rejects negative values', () {
      expect(parseMpvInt('-1'), isNull);
      expect(parseMpvInt('-2.5'), isNull);
    });
  });

  group('parseMpvDouble', () {
    test('accepts numeric text', () {
      expect(parseMpvDouble('0.512'), closeTo(0.512, 1e-9));
      expect(parseMpvDouble('3'), closeTo(3, 1e-9));
      expect(parseMpvDouble(' 12.25 '), closeTo(12.25, 1e-9));
    });

    test('rejects invalid, non-finite and negative values', () {
      expect(parseMpvDouble(null), isNull);
      expect(parseMpvDouble(''), isNull);
      expect(parseMpvDouble('no'), isNull);
      expect(parseMpvDouble('NaN'), isNull);
      expect(parseMpvDouble('Infinity'), isNull);
      expect(parseMpvDouble('-0.5'), isNull);
    });
  });

  group('MpvPlaybackMetricsReader', () {
    test('reports unknown when no player is attached', () async {
      final reader = MpvPlaybackMetricsReader(playerResolver: () => null);
      final metrics = await reader.read();
      expect(metrics.playerAttached, isFalse);
      expect(metrics.hasValues, isFalse);
      expect(metrics.frameDropCount, isNull);
      expect(metrics.demuxerCacheDuration, isNull);
    });

    test('parses all four properties from the injected source', () async {
      final requested = <String>[];
      final reader = MpvPlaybackMetricsReader(
        propertyFetcher: (name) async {
          requested.add(name);
          switch (name) {
            case MpvPlaybackMetricsReader.frameDropCountProperty:
              return '42';
            case MpvPlaybackMetricsReader.decoderFrameDropCountProperty:
              return '7';
            case MpvPlaybackMetricsReader.mistimedFrameCountProperty:
              return '3';
            case MpvPlaybackMetricsReader.demuxerCacheDurationProperty:
              return '2.75';
            default:
              return null;
          }
        },
      );
      final metrics = await reader.read();
      expect(metrics.playerAttached, isTrue);
      expect(metrics.hasValues, isTrue);
      expect(metrics.frameDropCount, 42);
      expect(metrics.decoderFrameDropCount, 7);
      expect(metrics.mistimedFrameCount, 3);
      expect(metrics.demuxerCacheDuration, closeTo(2.75, 1e-9));
      expect(requested, [
        MpvPlaybackMetricsReader.frameDropCountProperty,
        MpvPlaybackMetricsReader.decoderFrameDropCountProperty,
        MpvPlaybackMetricsReader.mistimedFrameCountProperty,
        MpvPlaybackMetricsReader.demuxerCacheDurationProperty,
      ]);
    });

    test('a throwing property keeps the others and never throws', () async {
      final reader = MpvPlaybackMetricsReader(
        propertyFetcher: (name) async {
          if (name == MpvPlaybackMetricsReader.decoderFrameDropCountProperty) {
            throw StateError('mpv: property unavailable');
          }
          if (name == MpvPlaybackMetricsReader.mistimedFrameCountProperty) {
            return 'unavailable';
          }
          if (name == MpvPlaybackMetricsReader.demuxerCacheDurationProperty) {
            throw Exception('player closed');
          }
          return '9';
        },
      );
      final metrics = await reader.read();
      expect(metrics.frameDropCount, 9);
      expect(metrics.decoderFrameDropCount, isNull);
      expect(metrics.mistimedFrameCount, isNull);
      expect(metrics.demuxerCacheDuration, isNull);
      expect(metrics.playerAttached, isTrue);
    });

    test('a source that fails for every property yields all N/A', () async {
      final reader = MpvPlaybackMetricsReader(
        propertyFetcher: (name) async => throw StateError('no player'),
      );
      final metrics = await reader.read();
      expect(metrics.hasValues, isFalse);
      expect(metrics.playerAttached, isTrue);
    });
  });
}
