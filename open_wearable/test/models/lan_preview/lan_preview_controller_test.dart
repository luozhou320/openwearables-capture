import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:open_wearable/models/elastech_ble_diagnostic.dart';
import 'package:open_wearable/models/lan_preview/lan_preview_controller.dart';
import 'package:open_wearable/models/lan_preview/lan_preview_state.dart';
import 'package:open_wearable/models/logger.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:open_wearable/view_models/wearables_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => initLogger(Logger(level: Level.off)));

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
  });

  tearDown(() => debugDefaultTargetPlatformOverride = null);

  Future<void> waitFor(bool Function() condition) async {
    final deadline = DateTime.now().add(const Duration(seconds: 2));
    while (!condition()) {
      if (DateTime.now().isAfter(deadline)) {
        fail('Condition was not met before the test timeout.');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  test('last browser detaches fixture sources and reattaches with empty queues',
      () async {
    final elastech = ElasTechBleDiagnosticController();
    final wearables = WearablesProvider();
    final recorder = SensorRecorderProvider(elastechBleInput: elastech);
    addTearDown(() async {
      wearables.dispose();
      recorder.dispose();
      elastech.dispose();
      await Future<void>.delayed(Duration.zero);
    });
    final controller = LanPreviewController(autoInitialize: false, port: 0);
    final polar = recorder.polarSdk;
    addTearDown(controller.dispose);
    controller.updateSources(
      wearablesProvider: wearables,
      recorderProvider: recorder,
      elastech: elastech,
    );
    await controller.initialize();
    expect(controller.enabled, isFalse);
    expect(controller.state, LanPreviewState.disabled);
    expect(controller.token, hasLength(greaterThanOrEqualTo(32)));

    await controller.setEnabled(true);
    expect(
      controller.state,
      LanPreviewState.running,
      reason: controller.error ?? 'preview did not start',
    );
    expect(controller.port, isNonZero);
    final url = Uri.parse(controller.url!);
    final socket = await WebSocket.connect(
      url.replace(scheme: 'ws', host: '127.0.0.1', path: '/ws').toString(),
    );
    await waitFor(() => controller.clientCount == 1);
    expect(polar.lanWaveformPreviewRequested, isTrue);
    polar.acceptEvent({
      'event': 'connected',
      'device': 'PRIVATE-DEVICE-ID',
      'connection_segment': 2,
    });
    elastech.acceptEvent({
      'event': 'connection_state',
      'state': 2,
      'connection_segment': 4,
    });
    elastech.acceptEvent({
      'event': 'notification_ready',
      'ok': true,
      'connection_segment': 4,
    });
    elastech.acceptEvent({
      'event': 'notification',
      'raw_hex': 'fa12341eaa',
      'notification_index': 8,
      'connection_segment': 4,
      'host_monotonic_ns': 9007199254740993,
      'host_unix_ns': 1700000000000000001,
    });
    polar.acceptEvent({
      'event': 'ecg',
      'connection_segment': 2,
      'stream_run_id': 1,
      'host_monotonic_ns': 9007199254740994,
      'host_unix_ns': 1700000000000000002,
      'samples': [
        {'timestamp_ns': 9007199254740995, 'uv': 15},
      ],
    });

    final raw =
        await socket.first.timeout(const Duration(seconds: 2)) as String;
    final encoded = raw;
    final snapshot = jsonDecode(raw) as Map<String, dynamic>;
    expect(snapshot['recording'], isFalse);
    expect(snapshot['elastech']['connected'], isTrue);
    expect(snapshot['elastech']['samples'], isNotEmpty);
    expect(
      snapshot['elastech']['samples'][0]['host_monotonic_ns'],
      '9007199254740993',
    );
    expect(
      snapshot['polar']['ecg'][0]['device_timestamp_ns'],
      '9007199254740995',
    );
    for (final forbidden in [
      'participant',
      'device_id',
      'PRIVATE-DEVICE-ID',
      'mac_address',
    ]) {
      expect(encoded.toLowerCase(), isNot(contains(forbidden.toLowerCase())));
    }

    await socket.close();
    await waitFor(() => controller.clientCount == 0);
    expect(polar.lanWaveformPreviewRequested, isFalse);

    // These arrive with no browser attached and must not accumulate.
    elastech.acceptEvent({
      'event': 'notification',
      'raw_hex': 'fa01021eaa',
      'notification_index': 9,
      'connection_segment': 4,
      'host_monotonic_ns': 9007199254741000,
      'host_unix_ns': 1700000000000000010,
    });
    polar.acceptEvent({
      'event': 'ecg',
      'connection_segment': 2,
      'stream_run_id': 1,
      'host_monotonic_ns': 9007199254741001,
      'host_unix_ns': 1700000000000000011,
      'samples': [
        {'timestamp_ns': 9007199254741002, 'uv': 99},
      ],
    });
    final second = await WebSocket.connect(
      url.replace(scheme: 'ws', host: '127.0.0.1', path: '/ws').toString(),
    );
    final secondRaw =
        await second.first.timeout(const Duration(seconds: 2)) as String;
    final secondSnapshot = jsonDecode(secondRaw) as Map<String, dynamic>;
    expect(secondSnapshot['elastech']['samples'], isEmpty);
    expect(secondSnapshot['polar']['ecg'], isEmpty);
    await second.close();
    await waitFor(() => controller.clientCount == 0);

    await controller.setEnabled(false);
    expect(controller.enabled, isFalse);
    expect(controller.state, LanPreviewState.disabled);
    expect(polar.lanWaveformPreviewRequested, isFalse);
  });
}
