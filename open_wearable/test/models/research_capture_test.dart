import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:open_earable_flutter/open_earable_flutter.dart';
import 'package:open_wearable/models/capture_session_clock.dart';
import 'package:open_wearable/models/capture_telemetry.dart';
import 'package:open_wearable/models/elastech_ble_diagnostic.dart';
import 'package:open_wearable/models/research_capture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('decodes chunked frames and recovers from malformed framing', () {
    final decoder = ElasTechFrameDecoder();
    expect(decoder.decode([0, 0xfa, 0x20]).toList(), isEmpty);
    expect(
      decoder.decode([
        0xee,
        0x0a,
        0xaa,
        0xfa,
        1,
        2,
        3,
        0,
        0xfa,
        0xfa,
        0xaa,
        20,
        0xaa,
      ]).toList(),
      [
        [0xfa, 0x20, 0xee, 0x0a, 0xaa],
        [0xfa, 0xfa, 0xaa, 20, 0xaa],
      ],
    );
  });

  test('keeps both ear clocks, PCM signs and per-stream indices without belt',
      () async {
    final folder = await Directory.systemTemp.createTemp('research_ears');
    addTearDown(() => folder.delete(recursive: true));
    final telemetry = CaptureTelemetry();
    addTearDown(telemetry.dispose);
    final capture = await ResearchCapture.start(
      folder.path,
      () {},
      captureElasTechBle: false,
      telemetry: telemetry,
    );
    final sensor = _MicrophoneSensor();
    const first = SensorDoubleValue(values: [65535, 32768], timestamp: 1000000);
    const second = SensorDoubleValue(values: [32767, 0], timestamp: 1000125);
    expect(capture.observeSensor('left', sensor, first), same(first));
    capture.observeSensor('right', sensor, first);
    capture.observeSensor('left', sensor, second);
    await capture.close();
    capture.observeSensor('left', sensor, second);
    final text =
        await File('${folder.path}/research_observations.csv').readAsString();
    final samples = text
        .split('\n')
        .where((line) => line.contains('"sensor_sample"'))
        .toList();
    expect(samples, hasLength(3));
    expect(samples[0], contains('"left"'));
    expect(samples[0], contains(',1000000,-6,0,'));
    expect(samples[0], contains('""-1"",""-32768""'));
    expect(samples[1], contains('"right"'));
    expect(samples[1], contains(',1000000,-6,0,'));
    expect(samples[2], contains('"left"'));
    expect(samples[2], contains(',1000125,-6,1,'));
    expect(samples[2], contains('""32767"",""0""'));
    final manifest =
        jsonDecode(await File('${folder.path}/session.json').readAsString())
            as Map;
    expect(manifest['schema_version'], 4);
    expect(manifest['elastech_transport'], isNull);
    final streams = manifest['received_streams'] as List;
    expect(streams, hasLength(2));
    expect(streams.map((stream) => stream['received_samples']), [2, 1]);
  });

  test('records H10 and shared BLE without disconnecting preview on stop',
      () async {
    final clock = _StartupClock();
    final telemetry = CaptureTelemetry()..reset(isDemo: false);
    addTearDown(telemetry.dispose);
    final folder =
        await Directory.systemTemp.createTemp('research_capture_test');
    addTearDown(() => folder.delete(recursive: true));
    final input = _TestBleInput();
    input.connectForTest();
    addTearDown(input.dispose);

    final start = ResearchCapture.start(
      folder.path,
      () {},
      telemetry: telemetry,
      clock: clock,
      bleInput: input,
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    input.sendFrame();
    final capture = await start;
    addTearDown(capture.close);
    capture.observePolar(
      'H10',
      HeartRateSensorValue(heartRateBpm: 72, timestamp: 1),
    );
    capture.observePolar(
      'H10',
      HeartRateVariabilitySensorValue(
        rrIntervalsMs: [810, 820],
        rmssd: 10,
        sdnn: 5,
        timestamp: 2,
      ),
    );
    capture.mark('sync_marker');
    await capture.close();
    expect(input.connected, isTrue);
    expect(input.disconnects, 0);
    final previewCount = input.telemetry.belt!.count;
    input.sendFrame();
    expect(input.telemetry.belt!.count, previewCount + 1);

    final lines =
        await File('${folder.path}/research_observations.csv').readAsLines();
    final rows = lines.skip(1).map((line) => line.split(',')).toList();
    expect(rows.map((row) => row[2]), [
      '"session_start"',
      '"elastech_frame"',
      '"polar_hr"',
      '"polar_rr"',
      '"sync_marker"',
      '"session_stop"',
    ]);
    expect(rows[1].sublist(4, 7), ['8430', '10', '"fa20ee0aaa"']);
    expect(rows[2][7], '72');
    expect(rows[3][8], '"810;820"');
    expect(lines[2], contains('""ble_notification_index"":1'));
    expect(lines[2], contains('""host_monotonic_ns"":1000'));
    expect(rows[1].last, '1');
    final timestamps = rows.map((row) => int.parse(row[0])).toList();
    expect(timestamps, orderedEquals([...timestamps]..sort()));
    expect(rows.every((row) => int.parse(row[1]) > 0), isTrue);
    final manifest =
        jsonDecode(await File('${folder.path}/session.json').readAsString())
            as Map;
    final belt = (manifest['received_streams'] as List).single as Map;
    final frameTime = int.parse(rows[1][0]);
    expect(manifest['schema_version'], 4);
    expect(manifest['elastech_transport'], 'ble_smart_h_ffe1');
    expect(manifest['created_utc'], clock.startedUtc.toIso8601String());
    expect(
      manifest['clock_notes']['elapsed_clock_domain'],
      CaptureSessionClock.domain,
    );
    expect(belt['clock_domain'], CaptureSessionClock.domain);
    expect(belt['first_received_elapsed_us'], frameTime);
    expect(belt['last_received_elapsed_us'], frameTime);
    expect(
      belt['last_received_elapsed_us'],
      lessThanOrEqualTo(manifest['elapsed_us']),
    );
    expect(telemetry.clock, same(clock));
    expect(telemetry.belt!.beltHistory.single.elapsedUs, frameTime);
    expect(telemetry.belt!.rateFieldRaw, 10);
  });
}

class _TestBleInput extends ElasTechBleDiagnosticController {
  int disconnects = 0;
  int _notificationIndex = 0;

  void connectForTest() {
    acceptEvent({
      'event': 'connecting',
      'connection_segment': 1,
      'device': 'TEST-SMART-H',
    });
    acceptEvent({
      'event': 'connection_state',
      'connection_segment': 1,
      'state': 2,
    });
    acceptEvent({
      'event': 'notification_ready',
      'connection_segment': 1,
      'ok': true,
    });
  }

  @override
  Future<void> connectSmartH() async {
    connectForTest();
    sendFrame();
  }

  void sendFrame() {
    acceptEvent({
      'event': 'notification',
      'connection_segment': 1,
      'notification_index': ++_notificationIndex,
      'host_monotonic_ns': 1000,
      'host_unix_ns': 2000,
      'raw_hex': 'fa20ee0aaa',
    });
  }

  @override
  Future<void> disconnect() async {
    disconnects++;
    acceptEvent({'event': 'disconnected', 'connection_segment': 1});
  }
}

class _StartupClock extends CaptureSessionClock {
  int timeUs = 0;
  @override
  int get elapsedMicroseconds => timeUs++;
}

class _MicrophoneSensor extends Sensor<SensorDoubleValue> {
  _MicrophoneSensor()
      : super(
          sensorName: 'MICROPHONE',
          chartTitle: 'Microphone',
          shortChartTitle: 'Mic',
          timestampExponent: -6,
        );

  @override
  List<String> get axisNames => ['OUTER', 'INNER'];
  @override
  List<String> get axisUnits => ['ADC', 'ADC'];
  @override
  Stream<SensorDoubleValue> get sensorStream => const Stream.empty();
}
