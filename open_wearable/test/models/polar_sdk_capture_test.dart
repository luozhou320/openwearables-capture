import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:open_wearable/models/capture_telemetry.dart';
import 'package:open_wearable/models/logger.dart';
import 'package:open_wearable/models/polar_sdk_controller.dart';
import 'package:open_wearable/models/research_participant.dart';
import 'package:open_wearable/models/research_participant_registry.dart';
import 'package:open_wearable/models/research_capture.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_io.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => initLogger(Logger()));

  test(
      'official SDK batches preserve RR ticks, contact and nanosecond ECG times',
      () async {
    final directory = await Directory.systemTemp.createTemp('polar_capture_');
    addTearDown(() => directory.delete(recursive: true));
    final telemetry = CaptureTelemetry()..reset(isDemo: false);
    addTearDown(telemetry.dispose);
    final capture = await ResearchCapture.start(
      directory.path,
      () {},
      captureElasTechBle: false,
      telemetry: telemetry,
    );
    final controller = PolarSdkController(onEvent: capture.observeExternal);
    addTearDown(controller.dispose);
    controller.acceptEvent({
      'event': 'connected',
      'device': 'TEST-H10',
      'source': 'polar_sdk_8.3.0',
      'connection_segment': 1,
    });
    controller.acceptEvent({
      'event': 'hr',
      'device': 'TEST-H10',
      'source': 'polar_sdk_8.3.0',
      'host_monotonic_ns': 123456789,
      'samples': [
        {
          'bpm': 72,
          'rr_ms': [833, 834],
          'rr_raw_1024': [853, 854],
          'rr_available': true,
          'contact': false,
          'contact_supported': true,
        }
      ],
    });
    controller.acceptEvent({
      'event': 'ecg',
      'device': 'TEST-H10',
      'source': 'polar_sdk_8.3.0',
      'host_monotonic_ns': 987654321,
      'host_unix_ns': 1794534400000000000,
      'connection_segment': 1,
      'batch_index': 0,
      'samples': [
        {'uv': -321, 'timestamp_ns': 123456789012345678},
        {'uv': 450, 'timestamp_ns': 123456789020037985},
      ],
    });
    expect(controller.connected, isTrue);
    expect(controller.bpm, 72);
    expect(controller.rrMs, [833, 834]);
    controller.acceptEvent({
      'event': 'acc',
      'device': 'TEST-H10',
      'source': 'polar_sdk_8.3.0',
      'host_monotonic_ns': 987654322,
      'host_unix_ns': 1794534400000000000,
      'connection_segment': 1,
      'batch_index': 0,
      'samples': [
        {
          'timestamp_ns': 123456789012345678,
          'x_mg': -300,
          'y_mg': 0,
          'z_mg': 400,
        },
        {
          'timestamp_ns': 123456789017345678,
          'x_mg': 0,
          'y_mg': 0,
          'z_mg': 1000,
        },
      ],
    });
    final accStats = telemetry.streams.values.singleWhere(
      (stream) => stream.sensor == 'ACC',
    );
    expect(accStats.latest, 1000);
    expect(accStats.count, 2);
    controller.acceptEvent({
      'event': 'disconnected',
      'device': 'TEST-H10',
      'source': 'polar_sdk_8.3.0',
    });
    expect(controller.connected, isFalse);
    await capture.close();
    final csv = await File('${directory.path}/research_observations.csv')
        .readAsString();
    expect(csv, contains('833;834'));
    expect(csv, contains('[853,854]'));
    expect(csv, contains('123456789012345678'));
    const columns =
        'elapsed_us,host_monotonic_ns,host_unix_ns,connection_segment,'
        'batch_index,sample_index,device_timestamp_ns';
    final ecg = await File('${directory.path}/polar_ecg.csv').readAsLines();
    expect(ecg.first, '$columns,ecg_uv');
    expect(ecg, hasLength(3));
    final ecgElapsed = ecg[1].split(',').first;
    expect(
      ecg[1],
      '$ecgElapsed,987654321,1794534400000000000,1,0,0,123456789012345678,-321',
    );
    expect(
      ecg[2],
      '$ecgElapsed,987654321,1794534400000000000,1,0,1,123456789020037985,450',
    );
    final acc = await File('${directory.path}/polar_acc.csv').readAsLines();
    expect(acc.first, '$columns,x_mg,y_mg,z_mg');
    expect(acc, hasLength(3));
    expect(acc[1], endsWith(',1,0,0,123456789012345678,-300,0,400'));
    expect(acc[2], endsWith(',1,0,1,123456789017345678,0,0,1000'));
    expect(csv, contains('""contact"":false'));
    expect(csv, contains('polar_sdk_disconnected'));
    final manifest =
        jsonDecode(await File('${directory.path}/session.json').readAsString());
    expect(manifest['data_source'], 'physical_devices');
    expect(manifest['state'], 'completed_with_errors');
    expect(manifest['schema_version'], 4);
    expect(manifest['files'], containsAll(['polar_ecg.csv', 'polar_acc.csv']));
    expect(
      (manifest['clock_notes'] as Map).keys,
      containsAll([
        'host_monotonic_ns',
        'host_unix_ns',
        'clock_anchor',
        'polar_device_timestamp_ns',
        'polar_connection_segment',
      ]),
    );
    expect(manifest['received_streams'].last['received_samples'], 2);
    expect(manifest['clock_notes']['cross_device_accuracy'], isNull);
    final rows = csv.split('\n').where((r) => r.isNotEmpty).toList();
    for (final stream in manifest['received_streams'] as List) {
      final event = switch (stream['sensor']) {
        'HR' => 'polar_sdk_hr',
        'ECG' => 'polar_sdk_ecg_batch',
        'ACC' => 'polar_sdk_acc_batch',
        final other => throw StateError('Unexpected stream $other'),
      };
      final row = rows.lastWhere((r) => r.contains('"$event"'));
      if (event.endsWith('_batch')) {
        final batch = _eventPayload(row);
        expect(batch['n'], 2);
        expect(batch['first_timestamp_ns'], 123456789012345678);
        expect(batch, isNot(contains('samples')));
        expect(
          row.split(',').first,
          event == 'polar_sdk_ecg_batch' ? ecgElapsed : acc[1].split(',').first,
        );
      }
      expect(
        stream['last_received_elapsed_us'],
        int.parse(row.split(',').first),
      );
      expect(
        stream['last_received_elapsed_us'],
        lessThanOrEqualTo(manifest['elapsed_us']),
      );
    }
  });

  test('H10 clock results are recorded and a failure marks the session',
      () async {
    final directory = await Directory.systemTemp.createTemp('polar_clock_');
    addTearDown(() => directory.delete(recursive: true));
    final telemetry = CaptureTelemetry();
    addTearDown(telemetry.dispose);
    final capture = await ResearchCapture.start(
      directory.path,
      () {},
      captureElasTechBle: false,
      telemetry: telemetry,
    );
    final controller = PolarSdkController(onEvent: capture.observeExternal);
    addTearDown(controller.dispose);
    controller.acceptEvent({
      'event': 'time_set',
      'device': 'TEST-H10',
      'source': 'polar_sdk_8.3.0',
      'connection_segment': 1,
      'ok': true,
    });
    expect(controller.deviceTimeSet, isTrue);
    expect(controller.metadata['time_set'], controller.lastTimeSet);
    controller.acceptEvent({
      'event': 'time_set',
      'device': 'TEST-H10',
      'source': 'polar_sdk_8.3.0',
      'connection_segment': 2,
      'ok': false,
      'error': 'time_setup_feature_not_ready',
    });
    expect(controller.deviceTimeSet, isFalse);
    await capture.close();
    final rows =
        await File('${directory.path}/research_observations.csv').readAsLines();
    final timeEvents =
        rows.where((row) => row.contains('"polar_sdk_time_set"'));
    expect(timeEvents.map((row) => _eventPayload(row)['ok']), [true, false]);
    final manifest =
        jsonDecode(await File('${directory.path}/session.json').readAsString());
    expect(manifest['state'], 'completed_with_errors');
    expect(manifest['last_error'], 'Polar device time was not set');
  });

  test('H10 retains its target during reconnect and starts a new segment', () {
    final controller = PolarSdkController();
    addTearDown(controller.dispose);
    controller.acceptEvent({
      'event': 'connected',
      'device': 'TEST-H10',
      'connection_segment': 1,
    });
    controller.acceptEvent({
      'event': 'connection_lost',
      'device': 'TEST-H10',
      'connection_segment': 1,
    });
    expect(controller.connected, isFalse);
    expect(controller.reconnecting, isTrue);
    expect(controller.deviceId, 'TEST-H10');
    controller.acceptEvent({
      'event': 'connected',
      'device': 'TEST-H10',
      'connection_segment': 2,
    });
    expect(controller.connected, isTrue);
    expect(controller.reconnecting, isFalse);
    expect(controller.error, isNull);
    expect(controller.connectionSegment, 2);
    expect(controller.deviceTimeSet, isNull);
    expect(
      controller.metadata['requested_streams'],
      ['HR', 'RR', 'ECG', 'ACC'],
    );
    controller.recordWaveforms = false;
    expect(controller.metadata['requested_streams'], ['HR', 'RR']);
  });

  test('clock anchor records both Dart bounds and preserves channel failures',
      () async {
    final directory = await Directory.systemTemp.createTemp('clock_anchor_');
    addTearDown(() => directory.delete(recursive: true));
    final capture = await ResearchCapture.start(
      directory.path,
      () {},
      captureElasTechBle: false,
    );
    const native = {
      'host_monotonic_ns': 970000001,
      'host_monotonic_spread_ns': 2,
      'host_unix_ns': 1794534400000000000,
    };
    await capture.recordClockAnchor('session_start', () async => native);
    await capture.recordClockAnchor('periodic', () async {
      throw StateError('Clock channel unavailable');
    });
    await capture.close();
    final rows =
        await File('${directory.path}/research_observations.csv').readAsLines();
    final anchorRow = rows.singleWhere((row) => row.contains('"clock_anchor"'));
    final anchor = _eventPayload(anchorRow);
    expect(anchor['label'], 'session_start');
    expect(anchor['elapsed_us_after'], int.parse(anchorRow.split(',').first));
    expect(
      anchor['elapsed_us_before'],
      lessThanOrEqualTo(anchor['elapsed_us_after']),
    );
    for (final entry in native.entries) {
      expect(anchor[entry.key], entry.value);
    }
    final failure = _eventPayload(
      rows.singleWhere(
        (row) => row.contains('"clock_anchor_failed"'),
      ),
    );
    expect(failure['label'], 'periodic');
    expect(failure['error'], contains('Clock channel unavailable'));
    final manifest =
        jsonDecode(await File('${directory.path}/session.json').readAsString());
    expect(manifest['state'], 'completed');
  });

  test('synthetic and physical event sources cannot be mixed', () async {
    final directory = await Directory.systemTemp.createTemp('capture_sources_');
    addTearDown(() => directory.delete(recursive: true));
    final capture = await ResearchCapture.start(
      directory.path,
      () {},
      captureElasTechBle: false,
      demo: true,
    );
    expect(
      () =>
          capture.observeExternal({'event': 'hr', 'source': 'polar_sdk_8.3.0'}),
      throwsStateError,
    );
    await capture.close();
    final manifest =
        jsonDecode(await File('${directory.path}/session.json').readAsString());
    expect(manifest['data_source'], 'synthetic_demo');
    expect(await File('${directory.path}/session.json.tmp').exists(), isFalse);
  });

  test('a physical recording saves an immutable participant snapshot',
      () async {
    final directory =
        await Directory.systemTemp.createTemp('participant_capture_');
    addTearDown(() => directory.delete(recursive: true));
    final recorder = SensorRecorderProvider();
    addTearDown(recorder.dispose);
    final participant = ResearchParticipant(id: ' P-001 ', ageYears: 31);
    recorder.setResearchParticipant(participant);
    await recorder.startRecording(directory.path);
    expect(
      () => recorder.setResearchParticipant(null),
      throwsStateError,
    );
    await recorder.stopRecording(false);
    recorder.setResearchParticipant(
      ResearchParticipant(id: 'P-002', ageYears: 42),
    );
    final manifest =
        jsonDecode(await File('${directory.path}/session.json').readAsString());
    expect(manifest['configuration']['participant'], {
      'id': 'P-001',
      'age_years': 31,
      'estimated_hrmax_bpm': 189,
      'hrmax_formula': '220 - age_years',
    });
  });

  test('visits and recording numbers persist across app restarts', () async {
    final directory = await Directory.systemTemp.createTemp('participant_');
    addTearDown(() => directory.delete(recursive: true));

    Future<SensorRecorderProvider> openRecorder() async {
      final recorder = SensorRecorderProvider(
        participantDirectory: () async => directory,
      );
      await recorder.loadResearchParticipants();
      return recorder;
    }

    Future<Map<String, dynamic>> record(
      SensorRecorderProvider recorder,
      String folderName,
    ) async {
      final folder = await Directory('${directory.path}/$folderName').create();
      await recorder.startRecording(folder.path);
      await recorder.stopRecording(false);
      final manifest = jsonDecode(
        await File('${folder.path}/session.json').readAsString(),
      ) as Map<String, dynamic>;
      return manifest['configuration'] as Map<String, dynamic>;
    }

    final first = await openRecorder();
    addTearDown(first.dispose);
    expect(first.participants.nextParticipantId, 'P001');
    await first.saveParticipantProfile(
      const ResearchParticipantProfile(
        id: 'P001',
        name: 'Test Participant',
        birthYear: 1994,
        birthMonth: 11,
        sex: ParticipantSex.female,
        heightCm: 160,
        weightKg: 56,
      ),
    );
    final premature = await Directory('${directory.path}/premature').create();
    await expectLater(
      first.startRecording(premature.path),
      throwsStateError,
    );
    await first.startParticipantVisit(161, 55.5);
    final initial = await record(first, 'first');
    expect(initial['participant']['id'], 'P001');
    expect(initial['participant']['height_cm'], 161);
    expect(initial['participant']['weight_kg'], 55.5);
    expect(initial['visit']['id'], 'P001-V01');
    expect(initial['recording']['id'], 'P001-V01-R01');
    expect(initial['participant'], isNot(contains('name')));
    expect(initial['participant'], isNot(contains('birth_year')));

    final restarted = await openRecorder();
    addTearDown(restarted.dispose);
    expect(restarted.participants.selectedProfile?.name, 'Test Participant');
    expect(restarted.participants.selectedProfile?.weightKg, 55.5);
    expect(restarted.participants.nextParticipantId, 'P002');
    expect(restarted.participants.activeVisit?.id, 'P001-V01');
    final retry = await record(restarted, 'retry');
    expect(retry['recording']['id'], 'P001-V01-R02');

    await restarted.selectParticipantProfile(null);
    await restarted.selectParticipantProfile('P001');
    expect(restarted.participants.activeVisit, isNull);
    await restarted.resumeParticipantVisit();
    expect(restarted.participants.activeVisit?.nextRecordingId, 'P001-V01-R03');

    await restarted.startParticipantVisit(163, 57);
    final next = await record(restarted, 'next');
    expect(next['visit']['id'], 'P001-V02');
    expect(next['recording']['id'], 'P001-V02-R01');
    expect(next['participant']['height_cm'], 163);
    expect(next['participant']['weight_kg'], 57);
    expect(restarted.participants.visits.first.heightCm, 161);
  });

  test(
      'demo runs through recorder start, data, mark, stop and export without native calls',
      () async {
    final directory = await Directory.systemTemp.createTemp('dashboard_demo_');
    addTearDown(() => directory.delete(recursive: true));
    final recorder = SensorRecorderProvider();
    addTearDown(recorder.dispose);
    recorder.setResearchParticipant(
      ResearchParticipant(id: 'P-001', ageYears: 31),
    );
    await recorder.startRecording(directory.path, replayDemo: true);
    expect(recorder.isRecording, isTrue);
    expect(recorder.isDemoSession, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 1150));
    recorder.markResearchSyncEvent();
    await recorder.stopRecording(false);
    expect(recorder.isRecording, isFalse);
    final text = await File('${directory.path}/research_observations.csv')
        .readAsString();
    expect(text, contains('synthetic_demo'));
    expect(text, contains('DEMO-LEFT'));
    expect(text, contains('DEMO-RIGHT'));
    expect(text, contains('DEMO-BELT'));
    expect(text, contains('DEMO-H10'));
    expect(text, contains('sync_marker'));
    final manifest =
        jsonDecode(await File('${directory.path}/session.json').readAsString());
    expect(manifest['configuration']['not_for_analysis'], isTrue);
    expect(manifest['configuration']['participant'], isNull);
    expect(manifest['state'], 'completed');
    final length = text.length;
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(
      (await File('${directory.path}/research_observations.csv').readAsString())
          .length,
      length,
    );
  });
}

Map<String, dynamic> _eventPayload(String row) {
  final json = row.substring(row.indexOf('"{') + 1, row.lastIndexOf('}"') + 1);
  return jsonDecode(json.replaceAll('""', '"')) as Map<String, dynamic>;
}
