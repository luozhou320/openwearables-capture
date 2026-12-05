import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:open_wearable/models/capture_device_readiness.dart';
import 'package:open_wearable/models/elastech_ble_diagnostic.dart';
import 'package:open_wearable/models/logger.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_io.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => initLogger(Logger(level: Level.off)));

  late Directory directory;
  late ElasTechBleDiagnosticController belt;
  late SensorRecorderProvider recorder;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('live_health_');
    belt = ElasTechBleDiagnosticController();
    recorder = SensorRecorderProvider(elastechBleInput: belt);
  });

  tearDown(() async {
    await recorder.stopRecording(false);
    recorder.dispose();
    belt.dispose();
    await directory.delete(recursive: true);
  });

  void connectBelt({int lastNotificationAgeMs = 0}) {
    belt.acceptEvent({
      'event': 'connecting',
      'connection_segment': 1,
      'device': 'TEST-BELT',
    });
    belt.acceptEvent({
      'event': 'connection_state',
      'connection_segment': 1,
      'state': 2,
    });
    belt.acceptEvent({
      'event': 'notification_ready',
      'ok': true,
      'connection_segment': 1,
    });
    belt.acceptEvent({
      'event': 'notification',
      'raw_hex': 'fa1f5c09aa',
      'notification_index': 1,
      'connection_segment': 1,
      'host_monotonic_ns': 1,
      'host_unix_ns':
          (DateTime.now().microsecondsSinceEpoch - lastNotificationAgeMs * 1000) *
              1000,
    });
  }

  test('belt row appears only when the session includes the belt', () async {
    connectBelt();
    await recorder.startRecording(directory.path);
    expect(recorder.isRecording, isTrue);
    expect(recorder.liveDeviceHealth.any((d) => d.id == 'elastech'), isFalse);

    recorder.debugSessionIncludesBelt = true;
    final row =
        recorder.liveDeviceHealth.singleWhere((d) => d.id == 'elastech');
    expect(row.state, CaptureDeviceReadinessState.ready);
    expect(row.detail, 'Respiration data receiving');
  });

  test('stale belt data surfaces a warning row', () async {
    connectBelt(lastNotificationAgeMs: 5000);
    await recorder.startRecording(directory.path);
    recorder.debugSessionIncludesBelt = true;
    final row =
        recorder.liveDeviceHealth.singleWhere((d) => d.id == 'elastech');
    expect(row.state, CaptureDeviceReadinessState.warning);
    expect(row.detail, contains('2 seconds'));
  });

  test('mid-session belt disconnect keeps an error row visible', () async {
    connectBelt();
    await recorder.startRecording(directory.path);
    recorder.debugSessionIncludesBelt = true;

    belt.acceptEvent({'event': 'disconnected', 'connection_segment': 1});
    final row =
        recorder.liveDeviceHealth.singleWhere((d) => d.id == 'elastech');
    expect(row.state, CaptureDeviceReadinessState.error);
    expect(row.detail, 'Respiration belt disconnected');

    await recorder.stopRecording(false);
    expect(recorder.liveDeviceHealth.any((d) => d.id == 'elastech'), isFalse);
  });
}
