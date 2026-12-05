import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_wearable/models/capture_telemetry.dart';
import 'package:open_wearable/models/research_capture.dart';
import 'package:open_wearable/models/session_sync_status.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('arrival readiness distinguishes missing and stale from calibration',
      () {
    final sync = SessionSyncStatus()
      ..expect('belt', 'ElasTech')
      ..expect('ecg', 'H10 ECG');
    expect(sync.received('belt', 1000), false);
    expect(sync.waiting, ['H10 ECG']);
    expect(sync.received('ecg', 9000000), true);
    expect(sync.readyAtUs, 9000000);
    expect(sync.stale(9000000), ['ElasTech']);
    expect(sync.received('belt', 9001000), false);
    expect(sync.stale(9001000), isEmpty);
    expect(sync.toJson()['cross_device_accuracy_us'], isNull);
    expect(sync.toJson()['hardware_shared_clock'], false);
  });

  test('late stream recovery is recorded without a permanent capture error',
      () async {
    final dir = await Directory.systemTemp.createTemp('sync_recovery_');
    addTearDown(() => dir.delete(recursive: true));
    final telemetry = CaptureTelemetry();
    addTearDown(telemetry.dispose);
    final capture = await ResearchCapture.start(
      dir.path,
      () {},
      captureElasTechBle: false,
      telemetry: telemetry,
      metadata: {
        'expected_inputs': [
          {'key': 'polar:ECG', 'label': 'H10 ECG'},
        ],
      },
    );
    capture.observeExternal({
      'event': 'stream_state',
      'stream': 'ECG',
      'state': 'delayed',
      'message': 'Still waiting',
    });
    expect(capture.synchronization.warnings, isNotEmpty);
    capture.observeExternal(
      {'event': 'stream_state', 'stream': 'ECG', 'state': 'receiving'},
    );
    capture.observeExternal({
      'event': 'error',
      'message': 'Old run error',
      'stale_stream_event': true,
    });
    capture.observeExternal({
      'event': 'ecg',
      'stale_stream_event': true,
      'connection_segment': 1,
      'samples': [
        {'timestamp_ns': 9, 'uv': -999},
      ],
    });
    capture.observeExternal({
      'event': 'ecg',
      'connection_segment': 2,
      'batch_index': 0,
      'host_monotonic_ns': 123456789000,
      'samples': [
        {'timestamp_ns': 847123456789123456, 'uv': 44},
      ],
    });
    capture.updateConfiguration('polar', {
      'stream_settings': {
        'ECG': {'sample_rate_hz': 130},
      },
    });
    await capture.close();
    final manifest =
        jsonDecode(await File('${dir.path}/session.json').readAsString());
    expect(manifest['state'], 'completed');
    expect(manifest['last_error'], isNull);
    expect(manifest['synchronization']['active_timing_warnings'], isEmpty);
    expect(
      manifest['synchronization']['all_inputs_first_seen_elapsed_us'],
      isNotNull,
    );
    expect(manifest['configuration']['polar']['stream_settings'], isNotEmpty);
    expect(
      await File('${dir.path}/polar_ecg.csv').readAsString(),
      contains('847123456789123456'),
    );
    expect(
      await File('${dir.path}/research_observations.csv').readAsString(),
      contains('Still waiting'),
    );
  });

  test(
      'stopping before a requested input arrives keeps the missing input visible',
      () async {
    final dir = await Directory.systemTemp.createTemp('sync_missing_');
    addTearDown(() => dir.delete(recursive: true));
    final capture = await ResearchCapture.start(
      dir.path,
      () {},
      captureElasTechBle: false,
      metadata: {
        'expected_inputs': [
          {'key': 'audio', 'label': 'Audio'},
        ],
      },
    );
    await capture.close();
    final manifest =
        jsonDecode(await File('${dir.path}/session.json').readAsString());
    expect(manifest['state'], 'completed_with_missing_inputs');
    expect(manifest['synchronization']['never_received'], ['Audio']);
  });

  test('async anchor rows use completion time while keeping bracketing bounds',
      () async {
    final dir = await Directory.systemTemp.createTemp('sync_anchor_');
    addTearDown(() => dir.delete(recursive: true));
    final capture =
        await ResearchCapture.start(dir.path, () {}, captureElasTechBle: false);
    final completer = Completer<Map<String, dynamic>>();
    final pending =
        capture.recordClockAnchor('delayed', () => completer.future);
    await Future<void>.delayed(const Duration(milliseconds: 3));
    capture.mark('during_anchor');
    completer.complete({'host_monotonic_ns': 999, 'host_unix_ns': 1111});
    await pending;
    await capture.close();
    final lines =
        await File('${dir.path}/research_observations.csv').readAsLines();
    final stamps = lines
        .skip(1)
        .where((s) => s.isNotEmpty)
        .map((s) => int.parse(s.split(',').first))
        .toList();
    expect(stamps, orderedEquals([...stamps]..sort()));
    final manifest =
        jsonDecode(await File('${dir.path}/session.json').readAsString());
    final anchor = manifest['synchronization']['clock_anchors'][0];
    expect(
      anchor['elapsed_us_after'],
      greaterThan(anchor['elapsed_us_before']),
    );
  });

  test('audio anchors exclude preview and deduplicate final snapshots',
      () async {
    final dir = await Directory.systemTemp.createTemp('sync_audio_');
    addTearDown(() => dir.delete(recursive: true));
    final capture = await ResearchCapture.start(
      dir.path,
      () {},
      captureElasTechBle: false,
      metadata: {
        'expected_inputs': [
          {'key': 'audio', 'label': 'Audio'},
        ],
      },
    );
    capture.observeAudioTiming({
      'event': 'audio_timestamp_anchor',
      'recording_path': '/tmp/preview.wav',
    });
    expect(capture.synchronization.readyAtUs, isNull);
    final event = <String, dynamic>{
      'event': 'audio_timestamp_anchor',
      'recording_path': '${dir.path}/inner.wav',
      'record_id': 'a',
      'event_sequence': 1,
      'segment': 1,
      'file_frame_position': 48000,
      'host_monotonic_ns': 1234000000,
      'file_frames_written': 49000,
      'mapping_status': 'anchored_assuming_no_overrun',
    };
    capture.observeAudioTiming(event);
    capture.observeAudioTiming(event);
    capture.observeAudioTiming({
      ...event,
      'event': 'audio_timing_unavailable',
      'event_sequence': 2,
      'invalidates_segment': true,
    });
    await capture.close();
    final manifest =
        jsonDecode(await File('${dir.path}/session.json').readAsString());
    final audio = manifest['synchronization']['audio']['a:1'];
    expect(audio['latest_anchor']['file_frame_position'], 48000);
    expect(audio['mapping_invalidated'], true);
    expect(audio['recording_path'], 'inner.wav');
    final lines =
        await File('${dir.path}/research_observations.csv').readAsLines();
    expect(
      lines.where((s) => s.contains('"audio_timestamp_anchor"')),
      hasLength(1),
    );
  });
}
