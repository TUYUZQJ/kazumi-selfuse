import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/request/core/json_decode_pool.dart';

/// Counts offloads and records the exact source handed to the runner.
class _RecordingRunner {
  int calls = 0;
  String? lastSource;
  int? lastLength;

  Future<dynamic> call(String source) async {
    calls++;
    lastSource = source;
    lastLength = source.length;
    return jsonDecode(source);
  }
}

void main() {
  group('JsonDecodePool small payloads', () {
    test('decodes a Map on the main isolate without offloading', () async {
      final runner = _RecordingRunner();
      final pool = JsonDecodePool(isolateRunner: runner.call);

      final result = await pool.decode('{"code":0,"data":{"id":7}}');

      expect(runner.calls, 0);
      expect(result, isA<Map>());
      expect((result as Map)['code'], 0);
      expect((result['data'] as Map)['id'], 7);
    });

    test('decodes a List on the main isolate without offloading', () async {
      final runner = _RecordingRunner();
      final pool = JsonDecodePool(isolateRunner: runner.call);

      final result = await pool.decode('["a","b",{"c":1}]');

      expect(runner.calls, 0);
      expect(result, isA<List>());
      expect(result as List, hasLength(3));
      expect((result[2] as Map)['c'], 1);
    });
  });

  group('JsonDecodePool large payloads', () {
    test('offloads a >64KB body to the runner with the full source', () async {
      final runner = _RecordingRunner();
      final pool = JsonDecodePool(isolateRunner: runner.call);
      final body = '{"k":"${'a' * (70 * 1024)}"}';

      final result = await pool.decode(body);

      expect(runner.calls, 1);
      expect(runner.lastSource, body);
      expect(runner.lastLength, body.length);
      expect((result as Map)['k'], 'a' * (70 * 1024));
    });

    test('uses the shared constant as the default threshold', () {
      final pool = JsonDecodePool();
      expect(pool.thresholdBytes, kJsonIsolateThreshold);
      expect(kJsonIsolateThreshold, 64 * 1024);
    });
  });

  group('JsonDecodePool threshold boundary', () {
    test('17 chars with thresholdBytes 16 goes to the runner', () async {
      final runner = _RecordingRunner();
      final pool = JsonDecodePool(
        thresholdBytes: 16,
        isolateRunner: runner.call,
      );
      const body = '{"k":"012345678"}'; // 17 code units

      expect(body.length, 17);
      await pool.decode(body);

      expect(runner.calls, 1);
      expect(runner.lastSource, body);
    });

    test('16 chars with thresholdBytes 16 stays on the main isolate', () async {
      final runner = _RecordingRunner();
      final pool = JsonDecodePool(
        thresholdBytes: 16,
        isolateRunner: runner.call,
      );
      const body = '{"k":"01234567"}'; // 16 code units

      expect(body.length, 16);
      final result = await pool.decode(body);

      expect(runner.calls, 0);
      expect((result as Map)['k'], '01234567');
    });
  });

  group('JsonDecodePool error type', () {
    test('invalid small JSON throws FormatException', () {
      final runner = _RecordingRunner();
      final pool = JsonDecodePool(isolateRunner: runner.call);

      expect(pool.decode('{not json'), throwsFormatException);
      expect(runner.calls, 0);
    });

    test('empty string throws FormatException like jsonDecode', () {
      final pool = JsonDecodePool(isolateRunner: _RecordingRunner().call);

      expect(pool.decode(''), throwsFormatException);
    });

    test('invalid large JSON throws FormatException through the runner', () {
      final runner = _RecordingRunner();
      final pool = JsonDecodePool(isolateRunner: runner.call);
      final body = '{${'a' * (70 * 1024)}';

      expect(pool.decode(body), throwsFormatException);
      expect(runner.calls, 1);
    });

    test(
      'invalid >64KB JSON throws FormatException from a real isolate',
      () async {
        final body = '{${'a' * (70 * 1024)}';
        expect(body.length, greaterThan(kJsonIsolateThreshold));

        await expectLater(
          JsonDecodePool().decode(body),
          throwsA(isA<FormatException>()),
        );
      },
    );

    test('large valid JSON decodes through a real isolate', () async {
      final body = '{"k":"${'b' * (70 * 1024)}"}';

      final result = await JsonDecodePool().decode(body);

      expect((result as Map)['k'], 'b' * (70 * 1024));
    });
  });

  group('decodeJsonAdaptive', () {
    test('parses a small payload with the default pool', () async {
      final result = await decodeJsonAdaptive('{"title":"葬送的芙莉莲"}');

      expect((result as Map)['title'], '葬送的芙莉莲');
    });

    test('parses a small List with an injected pool', () async {
      final runner = _RecordingRunner();
      final pool = JsonDecodePool(isolateRunner: runner.call);

      final result = await decodeJsonAdaptive('[1,2,3]', pool: pool);

      expect(result, [1, 2, 3]);
      expect(runner.calls, 0);
    });

    test('keeps FormatException for invalid input', () {
      expect(decodeJsonAdaptive('<html>oops</html>'), throwsFormatException);
    });
  });
}
