import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_wearable/models/polar_sdk_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  PolarSdkController connectedController({
    void Function(Map<String, dynamic>)? onEvent,
  }) {
    final controller = PolarSdkController(onEvent: onEvent);
    addTearDown(controller.dispose);
    controller.acceptEvent({
      'event': 'connected',
      'device': 'TEST-H10',
      'connection_segment': 1,
    });
    return controller;
  }

  Map<String, dynamic> state(
    String stream,
    String value, {
    int segment = 1,
    int run = 1,
    String? message,
  }) =>
      {
        'event': 'stream_state',
        'stream': stream,
        'state': value,
        'connection_segment': segment,
        'stream_run_id': run,
        'host_monotonic_ns': 123456000,
        if (message != null) 'message': message,
      };

  test('startup delay recovers independently for each stream and keeps history',
      () {
    final history = <Map<String, dynamic>>[];
    final controller = connectedController(onEvent: history.add);
    for (final stream in ['ECG', 'ACC']) {
      controller.acceptEvent(state(stream, 'starting'));
      controller.acceptEvent(state(stream, 'delayed'));
    }
    expect(controller.error, isNull);
    expect(controller.streamWarnings.keys, unorderedEquals(['ECG', 'ACC']));

    controller.acceptEvent(state('ECG', 'receiving'));
    expect(controller.error, isNull);
    expect(controller.streamWarnings.keys, ['ACC']);
    controller.acceptEvent(state('ACC', 'receiving'));
    expect(controller.streamWarnings, isEmpty);
    expect(
      history.where((event) => event['state'] == 'delayed').length,
      2,
    );
    expect(
      (controller.metadata['stream_states'] as Map)['ECG']['state'],
      'receiving',
    );
  });

  test('stop before the first batch clears waiting warnings without an error',
      () {
    final controller = connectedController();
    controller.acceptEvent(state('ECG', 'starting'));
    controller.acceptEvent(state('ECG', 'delayed'));
    controller.acceptEvent(state('ECG', 'stopped'));
    expect(controller.streamWarnings, isEmpty);
    expect(controller.error, isNull);
    expect(controller.streamStates['ECG']?['state'], 'stopped');
  });

  test('real failures remain distinct from recoverable first-batch delays', () {
    final controller = connectedController();
    controller.acceptEvent(state('ECG', 'failed', message: 'ECG unavailable'));
    controller.acceptEvent(state('ACC', 'delayed'));
    expect(controller.error, 'ECG unavailable');
    controller.acceptEvent(state('ACC', 'receiving'));
    expect(controller.error, 'ECG unavailable');
    controller.acceptEvent(state('ECG', 'receiving'));
    expect(controller.error, isNull);
  });

  test('late callbacks from a previous run cannot overwrite the new run', () {
    final history = <Map<String, dynamic>>[];
    final controller = connectedController(onEvent: history.add);
    controller.acceptEvent(state('ECG', 'delayed'));
    controller.acceptEvent(state('ECG', 'starting', run: 2));
    controller.acceptEvent(state('ECG', 'receiving', run: 2));
    controller.acceptEvent(state('ECG', 'stopped'));
    controller.acceptEvent({
      'event': 'error',
      'stream': 'ECG',
      'message': 'Old stream failed',
      'connection_segment': 1,
      'stream_run_id': 1,
    });
    expect(controller.error, isNull);
    expect(controller.streamStates['ECG']?['state'], 'receiving');
    expect(controller.streamWarnings, isEmpty);
    expect(
      history.where((event) => event['stale_stream_event'] == true).length,
      2,
    );

    controller.acceptEvent({
      'event': 'connected',
      'device': 'TEST-H10',
      'connection_segment': 2,
    });
    controller.acceptEvent(state('ACC', 'starting', segment: 2, run: 3));
    controller.acceptEvent(state('ACC', 'receiving', segment: 2, run: 3));
    controller.acceptEvent(state('ACC', 'stopped', segment: 1, run: 2));
    expect(controller.streamStates['ACC']?['state'], 'receiving');
    expect(history.last['stale_stream_event'], isTrue);
  });

  test('metadata snapshots actual settings and preserves time command bounds',
      () {
    final controller = connectedController();
    controller.acceptEvent({
      'event': 'time_set',
      'connection_segment': 1,
      'ok': true,
      'host_monotonic_ns_before': 1000000000,
      'host_monotonic_ns_after': 2018000000,
      'command_duration_ns': 1018000000,
      'accuracy_verified': false,
      'accuracy_ns': null,
    });
    controller.acceptEvent(state('ACC', 'starting'));
    controller.acceptEvent({
      'event': 'stream_settings',
      'stream': 'ACC',
      'connection_segment': 1,
      'stream_run_id': 1,
      'selected': {'SAMPLE_RATE': 200, 'RANGE': 8},
    });
    final before = controller.metadata;
    controller.acceptEvent(state('ACC', 'delayed'));
    expect(before['active_stream_warnings'], isEmpty);
    expect((before['stream_states'] as Map)['ACC']['state'], 'starting');
    expect(
      (before['stream_settings'] as Map)['ACC']['selected']['SAMPLE_RATE'],
      200,
    );
    expect(before['device_time_set'], isTrue);
    expect(before['clock_accuracy_verified'], isFalse);
    expect(before['clock_accuracy_ns'], isNull);
    expect(
      (before['time_set'] as Map)['command_duration_ns'],
      1018000000,
    );
  });

  test('one-click H10 connection skips nonconnectable devices', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    const permissions =
        MethodChannel('flutter.baseflow.com/permissions/methods');
    const events = MethodChannel('edu.kit.teco.openWearable/polar_sdk/events');
    messenger.setMockMethodCallHandler(PolarSdkController.methods,
        (call) async {
      calls.add(call);
      return null;
    });
    messenger.setMockMethodCallHandler(permissions, (call) async {
      if (call.method == 'requestPermissions') {
        return {
          for (final permission in call.arguments as List) permission: 1,
        };
      }
      return null;
    });
    messenger.setMockMethodCallHandler(events, (call) async => null);
    addTearDown(() {
      messenger.setMockMethodCallHandler(PolarSdkController.methods, null);
      messenger.setMockMethodCallHandler(permissions, null);
      messenger.setMockMethodCallHandler(events, null);
    });
    final controller = PolarSdkController();
    addTearDown(controller.dispose);

    await controller.scan(autoConnect: true);
    controller.acceptEvent({
      'event': 'found',
      'device': 'BUSY-H10',
      'name': 'Polar H10 busy',
      'connectable': false,
    });
    controller.acceptEvent({'event': 'scan_stopped'});
    await Future<void>.delayed(Duration.zero);
    expect(calls.where((call) => call.method == 'connect'), isEmpty);
    expect(controller.connecting, isFalse);
    expect(controller.error, contains('No connectable Polar H10 found'));

    await controller.scan(autoConnect: true);
    expect(controller.connecting, isTrue);
    controller.acceptEvent({
      'event': 'found',
      'device': 'TEST-H10',
      'name': 'Polar H10 test',
      'connectable': true,
    });
    await Future<void>.delayed(const Duration(milliseconds: 10));
    final connect = calls.singleWhere((call) => call.method == 'connect');
    expect(connect.arguments, {'device': 'TEST-H10'});
    controller.acceptEvent({'event': 'scan_stopped'});
    controller.acceptEvent({
      'event': 'connected',
      'device': 'TEST-H10',
      'connection_segment': 1,
    });
    expect(controller.connected, isTrue);
    expect(controller.connecting, isFalse);
    expect(controller.error, isNull);
  });

  test('Live Data preview and recording share the waveform request lifecycle',
      () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    const permissions =
        MethodChannel('flutter.baseflow.com/permissions/methods');
    const events = MethodChannel('edu.kit.teco.openWearable/polar_sdk/events');
    messenger.setMockMethodCallHandler(PolarSdkController.methods,
        (call) async {
      calls.add(call);
      return null;
    });
    messenger.setMockMethodCallHandler(permissions, (call) async {
      if (call.method == 'requestPermissions') {
        return {
          for (final permission in call.arguments as List) permission: 1,
        };
      }
      return null;
    });
    messenger.setMockMethodCallHandler(events, (call) async => null);
    addTearDown(() {
      messenger.setMockMethodCallHandler(PolarSdkController.methods, null);
      messenger.setMockMethodCallHandler(permissions, null);
      messenger.setMockMethodCallHandler(events, null);
    });
    final controller = PolarSdkController();
    addTearDown(controller.dispose);
    await controller.connect('TEST-H10');
    controller.acceptEvent({
      'event': 'connected',
      'device': 'TEST-H10',
      'connection_segment': 1,
    });
    calls.clear();
    List<bool> requests() => [
          for (final call in calls.where(
            (call) => call.method == 'setRecording',
          ))
            (call.arguments as Map)['streams'] as bool,
        ];

    await controller.setWaveformPreview(true);
    await controller.setLanWaveformPreview(true);
    await controller.setRecording(true);
    await controller.setWaveformPreview(false);
    expect(requests(), [true, true, true, true]);
    await controller.setRecording(false);
    expect(controller.lanWaveformPreviewRequested, isTrue);
    expect(requests(), [true, true, true, true, true]);
    await controller.setLanWaveformPreview(false);
    expect(requests(), [true, true, true, true, true, false]);

    await controller.setWaveformPreview(true);
    calls.clear();
    controller.recordWaveforms = false;
    await Future<void>.delayed(Duration.zero);
    controller.recordWaveforms = true;
    await Future<void>.delayed(Duration.zero);
    controller.acceptEvent({
      'event': 'connection_lost',
      'device': 'TEST-H10',
      'connection_segment': 1,
    });
    controller.acceptEvent({
      'event': 'connected',
      'device': 'TEST-H10',
      'connection_segment': 2,
    });
    await Future<void>.delayed(Duration.zero);
    expect(requests(), [false, true, true]);

    controller.acceptEvent({
      'event': 'connection_lost',
      'device': 'TEST-H10',
      'connection_segment': 2,
    });
    await controller.setWaveformPreview(false);
    expect(requests(), [false, true, true, false]);
    calls.clear();
    controller.acceptEvent({
      'event': 'connected',
      'device': 'TEST-H10',
      'connection_segment': 3,
    });
    await Future<void>.delayed(Duration.zero);
    expect(requests(), isEmpty);
  });

  test(
      'stalled-link reset and GATT 22 reconnect cleanly resume streams on next segment',
      () {
    final history = <Map<String, dynamic>>[];
    final controller = connectedController(onEvent: history.add);

    controller.acceptEvent(
      state(
        'ECG',
        'delayed',
        message: 'Resetting stalled H10 BLE link and reconnecting…',
      ),
    );
    expect(
      controller.streamWarnings['ECG'],
      'Resetting stalled H10 BLE link and reconnecting…',
    );
    expect(controller.error, isNull);

    controller.acceptEvent({
      'event': 'connection_lost',
      'device': 'TEST-H10',
      'connection_segment': 1,
      'disconnect_reason': 'PAIRING_NEGOTIATION_FAILED',
      'gatt_status': 22,
    });
    expect(controller.connected, isFalse);
    expect(controller.reconnecting, isTrue);
    expect(controller.streamWarnings, isEmpty);
    expect(controller.error, 'H10 connection lost; reconnecting…');

    controller.acceptEvent({
      'event': 'connected',
      'device': 'TEST-H10',
      'connection_segment': 2,
    });
    expect(controller.connected, isTrue);
    expect(controller.reconnecting, isFalse);
    expect(controller.connectionSegment, 2);
    expect(controller.error, isNull);

    controller.acceptEvent({
      'event': 'time_set',
      'connection_segment': 2,
      'ok': true,
    });
    controller.acceptEvent(state('ECG', 'receiving', segment: 2, run: 2));
    controller.acceptEvent(state('ACC', 'receiving', segment: 2, run: 2));
    expect(controller.deviceTimeSet, isTrue);
    expect(controller.error, isNull);
    expect(controller.streamWarnings, isEmpty);
    expect(
      history.any(
        (e) =>
            e['event'] == 'connection_lost' &&
            e['disconnect_reason'] == 'PAIRING_NEGOTIATION_FAILED' &&
            e['gatt_status'] == 22,
      ),
      isTrue,
    );
  });
}
