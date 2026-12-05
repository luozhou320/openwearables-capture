import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:open_earable_flutter/open_earable_flutter.dart' hide logger;
import 'package:open_earable_flutter/src/managers/v2_sensor_handler.dart';
import 'package:open_wearable/models/audio_input_source.dart';
import 'package:open_wearable/models/earable_sd_session.dart';
import 'package:open_wearable/models/research_participant_registry.dart';
import 'package:open_wearable/models/logger.dart';
import 'package:open_wearable/view_models/audio_input_controller.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_io.dart';
import 'package:open_wearable/view_models/sensor_configuration_provider.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/local_recorder_models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => initLogger(Logger(level: Level.off)));

  EarableSdSession session() => EarableSdSession(
        sessionTag: 'P001-V01-R01_123456_',
        settleDuration: Duration.zero,
        onEvent: (event, details, device) {},
      );

  test(
      'SD lifecycle preserves rates and preview flags, excludes disabled sensors',
      () async {
    final ear = _Ear('left');
    final capture = session();
    await capture.prepare([ear]);
    expect(ear.calls, containsAllInOrder(['read', 'apply', 'prefix']));
    expect(ear.current[ear.mic]!.frequencyHz, 48000);
    expect(ear.current[ear.mic]!.recordData, false);
    expect(ear.current[ear.imu]!.streamData, true);
    await capture.start();
    expect(ear.current[ear.mic]!.recordData, true);
    expect(ear.current[ear.mic]!.streamData, false);
    expect(ear.current[ear.imu]!.recordData, true);
    expect(ear.current[ear.imu]!.frequencyHz, 25);
    expect(ear.current[ear.off]!.options, isEmpty);
    expect(await capture.stop(), isEmpty);
    expect(ear.current[ear.mic]!.recordData, false);
    expect(ear.current[ear.mic]!.frequencyHz, 48000);
    expect(ear.current[ear.imu]!.streamData, true);
    expect(capture.metadata.single['file_write_verified'], false);
    expect(
      capture.metadata.single['status'],
      'stopped_configuration_confirmed',
    );
  });

  test('left and right get distinct bounded safe prefixes', () async {
    final capture = session();
    final left = _Ear('left'), right = _Ear('right');
    await capture.prepare([left, right]);
    expect(left.prefix, startsWith('P001-V01-R01_123456_'));
    expect(left.prefix, isNot(right.prefix));
    expect(left.prefix.length, lessThanOrEqualTo(63));
    expect(capture.metadata.map((d) => d['side']), ['left', 'right']);
  });

  test('left and right prepare and start run concurrently across BLE links',
      () async {
    final capture = session();
    final left = _Ear('left')..delay = const Duration(milliseconds: 80);
    final right = _Ear('right')..delay = const Duration(milliseconds: 80);
    final prepareStarted = DateTime.now();
    await capture.prepare([left, right]);
    expect(left.maxConcurrentApply, lessThanOrEqualTo(1));
    expect(capture.metadata.map((d) => d['side']), ['left', 'right']);
    final startBegan = DateTime.now();
    await capture.start();
    final startElapsed = DateTime.now().difference(startBegan);
    expect(
      startElapsed.inMilliseconds,
      lessThan(145),
      reason: 'Parallel start should overlap both ears instead of serializing',
    );
    expect(
      DateTime.now().difference(prepareStarted).inMilliseconds,
      lessThan(400),
    );
  });

  test('prepare recovers from a transient TimeoutException during config read',
      () async {
    final capture = session();
    final ear = _Ear('left')..timeoutFirstReads = 1;
    await capture.prepare([ear]);
    expect(ear.calls.where((c) => c == 'read'), hasLength(2));
    expect(capture.contains(ear.deviceId), isTrue);
  });

  test('all-off input fails before recording and prefix changes', () async {
    final ear = _Ear('left');
    ear.current.updateAll((key, value) => value.copyWith(options: {}));
    await expectLater(session().prepare([ear]), throwsStateError);
    expect(ear.calls, ['read']);
  });

  test('disconnect cannot be reported as an SD stop; other ear still stops',
      () async {
    final capture = session();
    final left = _Ear('left'), right = _Ear('right');
    await capture.prepare([left, right]);
    await capture.start();
    capture.disconnected(left.deviceId);
    final errors = await capture.stop();
    expect(errors, hasLength(1));
    expect(left.current[left.mic]!.recordData, true);
    expect(right.current[right.mic]!.recordData, false);
    expect(capture.metadata.first['status'], 'stop_unconfirmed');
  });

  test('reconnect checks prefix and settings without restarting SD', () async {
    final capture = session();
    final ear = _Ear('left');
    await capture.prepare([ear]);
    await capture.start();
    capture.disconnected(ear.deviceId);
    ear.calls.clear();
    await capture.reattach(ear);
    expect(ear.calls, ['read']);
    ear.prefix = 'another_session_';
    await expectLater(capture.reattach(ear), throwsStateError);
    expect(await capture.stop(), hasLength(1));
  });

  test('partially submitted start is stopped on failure', () async {
    final capture = session();
    final ear = _Ear('left');
    await capture.prepare([ear]);
    ear.failAfterApply = true;
    await expectLater(capture.start(), throwsStateError);
    expect(ear.current[ear.mic]!.recordData, true);
    expect(await capture.stop(), isEmpty);
    expect(ear.current[ear.mic]!.recordData, false);
  });

  test(
      'phone recorder exports SD association and timing, never ear BLE sample files',
      () async {
    final directory = await Directory.systemTemp.createTemp('ear_sd_');
    final recorder = SensorRecorderProvider();
    final ear = _Ear('left');
    await recorder.addWearable(ear);
    expect(recorder.usesEarableSdStorage, true);
    await recorder.startRecording(directory.path);
    ear.sensor.controller.add(SensorDoubleValue(values: [12], timestamp: 100));
    await recorder.stopRecording(false);
    final manifest =
        jsonDecode(await File('${directory.path}/session.json').readAsString())
            as Map;
    final config = manifest['configuration'] as Map;
    final external = (config['external_recordings'] as List).single as Map;
    expect(external['filename_prefix'], ear.prefix);
    expect(external['status'], 'stopped_configuration_confirmed');
    expect((config['audio_requested'] as Map)['enabled'], false);
    expect(config['expected_inputs'], isEmpty);
    final csv = await File('${directory.path}/research_observations.csv')
        .readAsString();
    expect(csv, contains('earable_sd_start_requested'));
    expect(csv, contains('earable_sd_stopped'));
    expect(csv, isNot(contains('sensor_sample')));
    expect(
      await directory.list().where((f) => f.path.endsWith('.csv')).length,
      1,
    );
    expect(ear.sensor.controller.hasListener, false);
    recorder.dispose();
    await ear.sensor.controller.close();
    await Future<void>.delayed(Duration.zero);
    await directory.delete(recursive: true);
  });

  test(
      'consecutive sessions keep SD-only microphones but respect a later user Off choice',
      () async {
    final directory = await Directory.systemTemp.createTemp('ear_sd_repeat_');
    final recorder = SensorRecorderProvider();
    final ear = _Ear('left');
    final settings =
        SensorConfigurationProvider(sensorConfigurationManager: ear);
    for (final entry in ear.current.entries) {
      settings.addSensorConfiguration(
        entry.key,
        entry.value,
        markPending: false,
      );
    }
    recorder.sensorConfigurationsForCapture = () => {ear.deviceId: settings};
    await recorder.addWearable(ear);
    for (var run = 0; run < 2; run++) {
      await Directory('${directory.path}/run$run').create();
      await recorder.startRecording('${directory.path}/run$run');
      expect(ear.current[ear.mic]!.recordData, true);
      expect(ear.current[ear.mic]!.frequencyHz, 48000);
      await recorder.stopRecording(false);
      expect(ear.current[ear.mic]!.recordData, false);
      // GATT notifications can lag the readback. Neither a stale recording
      // report nor the later off report may erase the next-session selection.
      ear.events.add({...ear.current, ear.mic: ear.mic.values[1]});
      ear.events.add(Map.of(ear.current));
      final planned = settings.getSelectedConfigurationValue(ear.mic)
          as SensorConfigurationOpenEarableV2Value;
      expect(planned.recordData, true);
      expect(settings.isConfigurationPending(ear.mic), true);
    }
    settings.addSensorConfiguration(ear.mic, ear.mic.values.first);
    await Directory('${directory.path}/user_off').create();
    await recorder.startRecording('${directory.path}/user_off');
    expect(ear.current[ear.mic]!.recordData, false);
    expect(ear.current[ear.imu]!.recordData, true);
    await recorder.stopRecording(false);
    recorder.dispose();
    settings.dispose();
    await ear.events.close();
    await ear.sensor.controller.close();
    await Future<void>.delayed(Duration.zero);
    await directory.delete(recursive: true);
  });

  test('records external USB audio into phone session alongside OpenEarable SD',
      () async {
    final directory = await Directory.systemTemp.createTemp('ear_sd_usb_');
    const usbMic = AudioInputSource(
      id: '22:card=2;device=0',
      label: 'DJI Mic Mobile Receiver',
      kind: AudioInputSourceKind.external,
    );
    final fakeAudio = _FakeAudioInputPlatform(sources: const [usbMic]);
    final recorder = SensorRecorderProvider(audioInputPlatform: fakeAudio);
    final ear = _Ear('left');
    await recorder.addWearable(ear);
    await recorder.selectAudioInputSource(usbMic);
    expect(await recorder.applySelectedAudioInputSource(), true);
    expect(recorder.usesEarableSdStorage, true);
    expect(recorder.isAudioInputEnabled, true);

    await recorder.startRecording(directory.path);
    expect(fakeAudio.recordedFolders, [directory.path]);
    expect(fakeAudio.recordedSources, [usbMic]);
    expect(recorder.captureTelemetry.error, isNull);

    await recorder.stopRecording(false);
    expect(fakeAudio.stopRecordingCount, 1);

    final manifest =
        jsonDecode(await File('${directory.path}/session.json').readAsString())
            as Map;
    final config = manifest['configuration'] as Map;
    final storage = config['storage_policy'] as Map;
    final audioRequested = config['audio_requested'] as Map;
    final expected = (config['expected_inputs'] as List).cast<Map>();

    expect(storage['phone_audio'], 'phone_session_directory');
    expect(audioRequested['enabled'], true);
    expect(audioRequested['coexists_with_earable_sd'], true);
    expect(audioRequested['input_id'], usbMic.id);
    expect(audioRequested['input_label'], usbMic.label);
    expect(audioRequested['input_kind'], 'external');
    expect(audioRequested['dsp_disabled'], true);
    expect(expected.any((item) => item['key'] == 'audio'), true);

    recorder.dispose();
    await ear.events.close();
    await ear.sensor.controller.close();
    await Future<void>.delayed(Duration.zero);
    await directory.delete(recursive: true);
  });

  test(
      'preparation cancellation preserves the next recording ID and allows retry',
      () async {
    final directory =
        await Directory.systemTemp.createTemp('ear_sd_prepare_cancel_');
    final recordingDirectory = Directory('${directory.path}/formal_recording');
    final recorder = SensorRecorderProvider(
      participantDirectory: () async => directory,
    );
    final ear = _Ear('left')..delay = const Duration(milliseconds: 80);
    await recorder.loadResearchParticipants();
    await recorder.saveParticipantProfile(
      const ResearchParticipantProfile(
        id: 'P001',
        name: 'Demo',
        birthYear: 1990,
        birthMonth: 1,
        sex: ParticipantSex.undisclosed,
        heightCm: 170,
        weightKg: 65,
      ),
    );
    await recorder.startParticipantVisit(170, 65);
    await recorder.addWearable(ear);
    final participantFile =
        File('${directory.path}/research_participants.json');
    final beforePreparation = await participantFile.readAsString();

    final preparing = recorder.prepareRecording();
    await Future<void>.delayed(Duration.zero);
    await recorder.cancelRecordingPreparation();
    await expectLater(preparing, throwsStateError);
    expect(recorder.participants.activeVisit?.nextRecordingId, 'P001-V01-R01');
    expect(await participantFile.readAsString(), beforePreparation);
    expect(await recordingDirectory.exists(), false);

    await recorder.prepareRecording();
    expect(recorder.allDevicesReady, true);
    await recorder.cancelRecordingPreparation();
    expect(recorder.isPrepared, false);
    expect(recorder.participants.activeVisit?.nextRecordingId, 'P001-V01-R01');
    expect(await recordingDirectory.exists(), false);

    await recorder.prepareRecording();
    await recordingDirectory.create();
    await recorder.startRecording(recordingDirectory.path);
    expect(recorder.isRecording, true);
    expect(recorder.participants.activeVisit?.recordings, 1);
    expect(recorder.participants.activeVisit?.nextRecordingId, 'P001-V01-R02');
    await recorder.stopRecording(false);

    recorder.dispose();
    await ear.events.close();
    await ear.sensor.controller.close();
    await Future<void>.delayed(Duration.zero);
    await directory.delete(recursive: true);
  });

  test('aborts startup when a required external audio input fails to start',
      () async {
    final directory = await Directory.systemTemp.createTemp('ear_sd_usb_fail_');
    const usbMic = AudioInputSource(
      id: '22:card=2;device=0',
      label: 'DJI Mic Mobile Receiver',
      kind: AudioInputSourceKind.external,
    );
    final fakeAudio = _FakeAudioInputPlatform(
      sources: const [usbMic],
      failStartRecording: true,
    );
    final recorder = SensorRecorderProvider(audioInputPlatform: fakeAudio);
    final ear = _Ear('left');
    await recorder.addWearable(ear);
    await recorder.selectAudioInputSource(usbMic);
    expect(await recorder.applySelectedAudioInputSource(), true);

    await expectLater(
      recorder.startRecording(directory.path),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('Audio input failed to start'),
        ),
      ),
    );
    expect(recorder.isRecording, false);
    expect(
      recorder.captureTelemetry.error,
      contains('Audio input failed to start'),
    );

    await recorder.stopRecording(false);
    final csv = await File('${directory.path}/research_observations.csv')
        .readAsString();
    expect(csv, contains('audio_recording_start_failed'));

    recorder.dispose();
    await ear.events.close();
    await ear.sensor.controller.close();
    await Future<void>.delayed(Duration.zero);
    await directory.delete(recursive: true);
  });
}

class _FakeAudioInputPlatform implements AudioInputPlatform {
  _FakeAudioInputPlatform({
    required this.sources,
    this.failStartRecording = false,
  });

  final List<AudioInputSource> sources;
  final bool failStartRecording;
  final List<String> recordedFolders = [];
  final List<AudioInputSource> recordedSources = [];
  int stopRecordingCount = 0;

  @override
  Future<List<AudioInputSource>> listAudioInputSources() async => [
        AudioInputSource.systemDefault,
        ...sources,
      ];

  @override
  Future<bool> startMonitoring(
    AudioInputSource source,
    ValueChanged<double> onLevel,
  ) async =>
      true;

  @override
  Future<void> stopMonitoring() async {}

  @override
  Future<bool> startRecording(
    AudioInputSource source,
    String recordingFolderPath,
    ValueChanged<double> onLevel,
  ) async {
    recordedSources.add(source);
    recordedFolders.add(recordingFolderPath);
    return !failStartRecording;
  }

  @override
  Future<List<LocalRecorderDraftFile>> stopRecording() async {
    stopRecordingCount++;
    return const [];
  }

  @override
  Future<void> dispose() async {}
}

class _UnusedHandler implements V2SensorHandler {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

SensorConfigurationOpenEarableV2 _config(int id, String name, double rate) {
  final values = [
    for (final options in <Set<SensorConfigurationOption>>[
      {},
      {const RecordSensorConfigOption()},
      {const StreamSensorConfigOption()},
      {const RecordSensorConfigOption(), const StreamSensorConfigOption()},
    ])
      SensorConfigurationOpenEarableV2Value(
        frequencyHz: rate,
        frequencyIndex: 0,
        options: options,
      ),
  ];
  return SensorConfigurationOpenEarableV2(
    name: name,
    sensorId: id,
    values: values,
    maxStreamingFreqIndex: 0,
    sensorHandler: _UnusedHandler(),
  );
}

class _Ear extends Wearable
    implements
        SensorConfigurationManager,
        SensorConfigurationReadback,
        EdgeRecorderManager,
        StereoDevice,
        SensorManager {
  _Ear(this.deviceId)
      : super(
          name: 'OpenEarable',
          disconnectNotifier: WearableDisconnectNotifier(),
        ) {
    current = {mic: mic.values[1], imu: imu.values[2], off: off.values[0]};
  }
  final mic = _config(2, 'Microphones', 48000);
  final imu = _config(0, 'IMU', 25);
  final off = _config(1, 'Pressure', 10);
  final sensor = _Sensor();
  late Map<SensorConfiguration, SensorConfigurationOpenEarableV2Value> current;
  final calls = <String>[];
  final events = StreamController<
      Map<SensorConfiguration, SensorConfigurationValue>>.broadcast(sync: true);
  bool failAfterApply = false;
  int timeoutFirstReads = 0;
  Duration delay = Duration.zero;
  int _inFlightApply = 0;
  int maxConcurrentApply = 0;
  String prefix = 'old_';
  @override
  final String deviceId;
  @override
  Future<void> disconnect() async {}
  @override
  List<SensorConfiguration> get sensorConfigurations => [mic, imu, off];
  @override
  Stream<Map<SensorConfiguration, SensorConfigurationValue>>
      get sensorConfigurationStream => events.stream;
  @override
  Future<Map<SensorConfiguration, SensorConfigurationValue>>
      readSensorConfigurations({
    Duration timeout = const Duration(seconds: 5),
  }) async {
    calls.add('read');
    if (timeoutFirstReads > 0) {
      timeoutFirstReads -= 1;
      throw TimeoutException('Future not completed', timeout);
    }
    return Map.of(current);
  }

  @override
  Future<Map<SensorConfiguration, SensorConfigurationValue>>
      applySensorConfigurations(
    Map<SensorConfiguration, SensorConfigurationValue> requested, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    calls.add('apply');
    _inFlightApply++;
    if (_inFlightApply > maxConcurrentApply) {
      maxConcurrentApply = _inFlightApply;
    }
    if (delay > Duration.zero) {
      await Future<void>.delayed(delay);
    }
    _inFlightApply--;
    for (final entry in requested.entries) {
      current[entry.key] = entry.value as SensorConfigurationOpenEarableV2Value;
    }
    events.add(Map.of(current));
    if (failAfterApply) {
      failAfterApply = false;
      throw StateError('readback failed after write');
    }
    return Map.of(current);
  }

  @override
  Future<String> get filePrefix async => prefix;
  @override
  Future<void> setFilePrefix(String value) async {
    calls.add('prefix');
    prefix = value;
  }

  @override
  Future<DevicePosition?> get position async =>
      deviceId == 'left' ? DevicePosition.left : DevicePosition.right;
  @override
  Future<StereoDevice?> get pairedDevice async => null;
  @override
  Future<void> pair(StereoDevice device) async {}
  @override
  Future<void> unpair() async {}
  @override
  List<Sensor> get sensors => [sensor];
}

class _Sensor extends Sensor<SensorDoubleValue> {
  _Sensor()
      : super(
          sensorName: 'IMU',
          chartTitle: 'IMU',
          shortChartTitle: 'IMU',
          timestampExponent: -6,
        );
  final controller = StreamController<SensorDoubleValue>.broadcast(sync: true);
  @override
  List<String> get axisNames => ['x'];
  @override
  List<String> get axisUnits => ['raw'];
  @override
  Stream<SensorDoubleValue> get sensorStream => controller.stream;
}
