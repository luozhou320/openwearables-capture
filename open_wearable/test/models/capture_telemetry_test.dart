import 'package:flutter_test/flutter_test.dart';
import 'package:open_wearable/models/capture_session_clock.dart';
import 'package:open_wearable/models/capture_telemetry.dart';

void main() {
  test(
      'belt preview retains receipt times and unknown frequency without changing counts',
      () {
    final telemetry = CaptureTelemetry()..reset(isDemo: false);
    addTearDown(telemetry.dispose);
    for (var i = 0; i < 4000; i++) {
      telemetry.observe(
        'belt',
        'ELASTECH',
        [9500 + i % 100],
        elapsedUs: i * 50000,
        rateFieldRaw: i < 1020 ? 0 : 15,
      );
    }
    final belt = telemetry.belt!;
    expect(belt.count, 4000);
    expect(belt.observedRate, 20);
    expect(belt.maxReceiptGapUs, 50000);
    expect(belt.longGapCount, 0);
    expect(belt.beltHistory.length, 3601);
    expect(belt.beltHistory.first.elapsedUs, 19950000);
    expect(belt.beltHistory.first.rateFieldRaw, 0);
    expect(belt.beltHistory.last.rateFieldRaw, 15);
    expect(belt.lastReceivedUs, belt.beltHistory.last.elapsedUs);
    telemetry.observe(
      'belt',
      'ELASTECH',
      [9600],
      elapsedUs: 203000000,
      rateFieldRaw: 14,
    );
    expect(belt.longGapCount, 1);
    expect(belt.maxReceiptGapUs, 3050000);
    expect(belt.count, 4001);
  });

  test('batched frame history is bounded even when stamps are identical', () {
    final telemetry = CaptureTelemetry()..reset(isDemo: false);
    addTearDown(telemetry.dispose);
    for (var i = 0; i < 6000; i++) {
      telemetry.observe(
        'belt',
        'ELASTECH',
        [i],
        elapsedUs: 10,
        rateFieldRaw: 0,
      );
    }
    expect(telemetry.belt!.count, 6000);
    expect(telemetry.belt!.beltHistory.length, 5000);
    expect(telemetry.belt!.observedRate, 0);
    expect(telemetry.belt!.longGapCount, 0);
  });

  test('new session clears old clock, preview, errors and receipt statistics',
      () {
    final telemetry = CaptureTelemetry()..reset(isDemo: false);
    addTearDown(telemetry.dispose);
    final previous = telemetry.clock;
    telemetry.observe(
      'belt',
      'ELASTECH',
      [9500],
      elapsedUs: 10000000,
      rateFieldRaw: 15,
    );
    telemetry.reportError('disconnected');
    telemetry.finish();
    final next = CaptureSessionClock();
    telemetry.reset(isDemo: true, clock: next);
    expect(telemetry.clock, same(next));
    expect(telemetry.clock, isNot(same(previous)));
    expect(telemetry.belt, isNull);
    expect(telemetry.streams, isEmpty);
    expect(telemetry.error, isNull);
    expect(telemetry.active, isTrue);
    expect(telemetry.demo, isTrue);
    telemetry.observe(
      'demo',
      'ELASTECH',
      [9400],
      elapsedUs: 0,
      rateFieldRaw: 0,
    );
    expect(telemetry.belt!.count, 1);
    expect(telemetry.belt!.firstReceivedUs, 0);
  });
}
