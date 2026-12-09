import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kumaflow/services/kumaflow_brain/brain_http_gate.dart';
import 'package:kumaflow/services/kumaflow_brain/brain_wave_lane.dart';

DioException _rateLimited([String? retryAfter]) {
  final request = RequestOptions(path: '/api/wave/continue');
  final response = Response(requestOptions: request, statusCode: 429);
  if (retryAfter != null) {
    response.headers.add('retry-after', retryAfter);
  }
  return DioException(
    requestOptions: request,
    response: response,
    type: DioExceptionType.badResponse,
  );
}

void main() {
  group('BrainHttpGate', () {
    test('429 opens a shared pause and requests are skipped', () {
      final gate = BrainHttpGate.instance;
      gate.note429(_rateLimited('2'));
      expect(gate.isBlocked, isTrue);
      expect(gate.tryEnter(), isFalse);
      expect(gate.until.difference(DateTime.now()).inSeconds, lessThanOrEqualTo(3));
    });

    test('Retry-After wins over exponential backoff', () {
      final gate = BrainHttpGate.instance;
      gate.note429(_rateLimited('1'));
      expect(gate.until.difference(DateTime.now()).inSeconds,
          lessThanOrEqualTo(2));
    });

    test('success does not shorten an active pause', () {
      final gate = BrainHttpGate.instance;
      gate.note429(_rateLimited('3'));
      final before = gate.until;
      gate.noteSuccess();
      expect(gate.until, before);
    });
  });

  group('BrainWaveLane', () {
    test('latest queued caller wins and older ones are dropped', () async {
      final lane = BrainWaveLane.instance;
      final ran = <String>[];

      late final Future<void> Function() firstRun;
      firstRun = () async {
        ran.add('first');
        await Future<void>.delayed(const Duration(milliseconds: 10));
        try {
          // как в bridge.waveContinue: владелец сам снимает полосу
          lane.exit();
        } catch (_) {}
      };

      expect(lane.enter(firstRun), isTrue);
      expect(lane.enter(() async {
        ran.add('second');
      }), isFalse);
      expect(lane.enter(() async {
        ran.add('third');
      }), isFalse);

      await firstRun();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(ran, ['first', 'third']);
      expect(lane.isWaveInFlight, isFalse);
    });
  });
}
