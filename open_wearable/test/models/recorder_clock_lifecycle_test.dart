import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:open_earable_flutter/open_earable_flutter.dart' hide logger;
import 'package:open_wearable/models/logger.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_io.dart';
import 'package:open_wearable/view_models/wearables_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => initLogger(Logger(level: Level.off)));

  late Directory directory;
  late SensorRecorderProvider recorder;
  late WearablesProvider wearables;
  late List<_Ear> ears;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('clock_lifecycle_');
    recorder = SensorRecorderProvider();
    wearables = WearablesProvider()
      ..clockWritesBlocked = () => recorder.isRecordingLocked;
    ears = [];
  });

  tearDown(() async {
    await recorder.stopRecording(false);
    wearables.dispose();
    recorder.dispose();
    for (final ear in ears) {
      await ear.sensor.controller.close();
    }
    await Future<void>.delayed(Duration.zero);
    await directory.delete(recursive: true);
  });

  Future<_Ear> addEar(String id, {_Clock? clock}) async {
    final ear = _Ear(id, clock ?? _Clock());
    ears.add(ear);
    await recorder.addWearable(ear);
    return ear;
  }

  Future<List<List<String>>> rows() async =>
      (await File('${directory.path}/research_observations.csv').readAsLines())
          .map(_csvRow)
          .toList();

  test('start writes once, awaits the clock guard, then attaches sensors',
      () async {
    final lock = Completer<void>();
    final clock = _Clock()..onLock = () => lock.future;
    final ear = await addEar('left', clock: clock);
    final started = recorder.startRecording(directory.path);
    await clock.firstLock.future;
    expect(recorder.isRecordingLocked, isTrue);
    expect(clock.calls, ['write', 'lock']);
    expect(ear.sensor.listening.isCompleted, isFalse);
    lock.complete();
    await started;
    await ear.sensor.listening.future;
    await clock.firstProbe.future;
    expect(clock.timeSyncWritesAllowed, isFalse);
    expect(clock.calls.where((call) => call == 'write'), hasLength(1));
    ear.sensor.emit(1000);
    await recorder.stopRecording(false);
    expect(clock.timeSyncWritesAllowed, isTrue);
    expect(clock.calls.last, 'unlock');
    expect(
      (await rows()).where((row) => row[2] == 'sensor_sample'),
      hasLength(1),
    );
  });

  test('failed lock is released by startup rollback and can be retried',
      () async {
    final clock = _Clock()
      ..onLock = () async => throw TimeoutException('native write pending');
    await addEar('left', clock: clock);
    await expectLater(
      recorder.startRecording(directory.path),
      throwsA(isA<TimeoutException>()),
    );
    expect(recorder.isRecordingLocked, isFalse);
    expect(clock.timeSyncWritesAllowed, isTrue);
    expect(clock.calls.last, 'unlock');
    clock.onLock = null;
    await recorder.startRecording(directory.path);
    expect(recorder.isRecording, isTrue);
    expect(clock.timeSyncWritesAllowed, isFalse);
  });

  test('reconnect is measure-only and stores a new source-clock segment',
      () async {
    final original = await addEar('left');
    await recorder.startRecording(directory.path);
    await original.clock.firstProbe.future;
    original.sensor.emit(2000);
    await Future<void>.delayed(Duration.zero);
    recorder.removeWearable(original);
    final replacement = _Ear('left', _Clock());
    ears.add(replacement);
    wearables.addWearable(replacement);
    await recorder.addWearable(replacement);
    await replacement.sensor.listening.future
        .timeout(const Duration(seconds: 2));
    expect(replacement.clock.calls, isNot(contains('write')));
    expect(replacement.clock.calls, containsAllInOrder(['lock', 'probe']));
    expect(replacement.clock.isTimeSynchronized, isFalse);
    replacement.sensor.emit(100);
    await recorder.stopRecording(false);
    final samples = (await rows()).where((row) => row[2] == 'sensor_sample');
    expect(samples.map((row) => row.last).toList(), ['1', '2']);
    expect(samples.map((row) => row[10]).toList(), ['2000', '100']);
    expect(replacement.clock.timeSyncWritesAllowed, isTrue);
  });

  test('a mid-recording link loss stores the platform disconnect reason',
      () async {
    final ear = await addEar('left');
    await recorder.startRecording(directory.path);
    await ear.clock.firstProbe.future;

    // The BLE layer reports the reason through the shared notifier; firing it
    // is what reaches the recorder's disconnect listener in production.
    ear.notifier.notifyListeners(reason: 'Connection supervision timeout');
    await Future<void>.delayed(Duration.zero);
    await recorder.stopRecording(false);

    final drops =
        (await rows()).where((row) => row[2] == 'wearable_disconnected');
    expect(drops, hasLength(1));
    expect(drops.single.join('|'), contains('Connection supervision timeout'));
  });

  test('a drop without a platform reason is stored as unreported', () async {
    final ear = await addEar('left');
    await recorder.startRecording(directory.path);
    await ear.clock.firstProbe.future;
    recorder.removeWearable(ear);
    await recorder.stopRecording(false);

    final drops =
        (await rows()).where((row) => row[2] == 'wearable_disconnected');
    expect(drops, hasLength(1));
    expect(drops.single.join('|'), contains('unreported'));
  });

  test('stop cancels a pending probe and saves evidence before unlocking',
      () async {
    final pendingProbe = Completer<TimeSyncMeasurement>();
    final clock = _Clock()..onProbe = () => pendingProbe.future;
    clock.onCancel = () async {
      if (!pendingProbe.isCompleted) pendingProbe.complete(_measurement());
    };
    Map<String, dynamic>? manifestAtUnlock;
    clock.onUnlock = () async {
      manifestAtUnlock = jsonDecode(
        await File('${directory.path}/session.json').readAsString(),
      ) as Map<String, dynamic>;
    };
    final ear = await addEar('left', clock: clock);
    await recorder.startRecording(directory.path);
    ear.sensor.emit(1000);
    await clock.firstProbe.future;
    await recorder.stopRecording(false);
    expect(pendingProbe.isCompleted, isTrue);
    expect(manifestAtUnlock!['state'], 'completed');
    final synchronization = manifestAtUnlock!['synchronization'] as Map;
    final measurements =
        synchronization['latest_wearable_time_measurements'] as Map;
    expect((measurements['left'] as Map)['mode'], 'measure_only');
    expect(clock.calls.last, 'unlock');
  });

  test(
      'stop awaits reconnect lock and prevents late work entering next session',
      () async {
    final original = await addEar('left');
    await recorder.startRecording(directory.path);
    await original.clock.firstProbe.future;
    original.sensor.emit(2000);
    await Future<void>.delayed(Duration.zero);
    recorder.removeWearable(original);

    final lock = Completer<void>();
    final clock = _Clock()..onLock = () => lock.future;
    final replacement = await addEar('left', clock: clock);
    await clock.firstLock.future;
    expect(replacement.sensor.listening.isCompleted, isFalse);

    var didStop = false;
    final stopped = recorder.stopRecording(false).then((_) => didStop = true);
    await Future<void>.delayed(Duration.zero);
    final waitedForLock = !didStop;
    lock.complete();
    await stopped;

    expect(waitedForLock, isTrue);
    expect(clock.timeSyncWritesAllowed, isTrue);
    expect(clock.calls, isNot(contains('write')));
    expect(clock.calls, isNot(contains('probe')));
    expect(clock.calls.last, 'unlock');
    expect(replacement.sensor.listening.isCompleted, isFalse);
    replacement.sensor.emit(111);
    await Future<void>.delayed(Duration.zero);
    final firstRows = await rows();
    expect(
      firstRows.where((row) => row[2] == 'sensor_sample').map((row) => row[10]),
      ['2000'],
    );
    expect(
      firstRows.where((row) => row[2] == 'wearable_clock_segment'),
      hasLength(1),
    );

    clock.onLock = null;
    final next = await Directory('${directory.path}/next').create();
    await recorder.startRecording(next.path);
    await replacement.sensor.listening.future;
    replacement.sensor.emit(222);
    await recorder.stopRecording(false);
    final nextRows =
        (await File('${next.path}/research_observations.csv').readAsLines())
            .map(_csvRow);
    expect(
      nextRows.where((row) => row[2] == 'sensor_sample').map((row) => row[10]),
      ['222'],
    );
  });

  test('a later recording resumes probes and guards the clock again', () async {
    final ear = await addEar('left');
    await recorder.startRecording(directory.path);
    await ear.clock.firstProbe.future;
    await recorder.stopRecording(false);
    final firstProbeCount =
        ear.clock.calls.where((call) => call == 'probe').length;
    final second = await Directory('${directory.path}/second').create();
    await recorder.startRecording(second.path);
    await Future<void>.delayed(Duration.zero);
    expect(
      ear.clock.calls.where((call) => call == 'probe').length,
      greaterThan(firstProbeCount),
    );
    expect(ear.clock.timeSyncWritesAllowed, isFalse);
  });

  test('automatic sync rechecks recording policy after awaited side lookup',
      () async {
    final ear = _Ear('left', _Clock());
    ears.add(ear);
    final position = Completer<DevicePosition?>();
    ear.registerCapability<StereoDevice>(_Side(position.future));
    wearables.addWearable(ear);
    await Future<void>.delayed(Duration.zero);
    expect(ear.clock.calls, isEmpty);
    // No recorder registration: recording state blocks a pending auto-sync
    // independently of that particular device's SDK guard.
    await recorder.startRecording(directory.path);
    position.complete(DevicePosition.left);
    await Future<void>.delayed(Duration.zero);
    expect(ear.clock.calls, isEmpty);
  });
}

TimeSyncMeasurement _measurement({bool probeOnly = true}) =>
    TimeSyncMeasurement(
      deviceId: 'left',
      startedUnixUs: 1000000,
      completedUnixUs: 1000100,
      probeOnly: probeOnly,
      success: true,
      offsetApplied: !probeOnly,
      samples: const [],
    );

class _Clock implements TimeSynchronizable, TimeSyncDiagnostics {
  final calls = <String>[];
  final firstLock = Completer<void>();
  final firstProbe = Completer<void>();
  Future<void> Function()? onLock;
  Future<void> Function()? onUnlock;
  Future<void> Function()? onCancel;
  Future<TimeSyncMeasurement> Function()? onProbe;

  @override
  bool isTimeSynchronized = false;
  @override
  bool timeSyncWritesAllowed = true;
  @override
  TimeSyncMeasurement? lastTimeSyncMeasurement;

  @override
  Future<void> synchronizeTime() async {
    if (!timeSyncWritesAllowed) throw StateError('clock writes forbidden');
    calls.add('write');
    isTimeSynchronized = true;
    lastTimeSyncMeasurement = _measurement(probeOnly: false);
  }

  @override
  Future<void> setTimeSyncWritesAllowed(bool allowed) async {
    timeSyncWritesAllowed = allowed;
    calls.add(allowed ? 'unlock' : 'lock');
    if (allowed) {
      await onUnlock?.call();
    } else {
      if (!firstLock.isCompleted) firstLock.complete();
      await onLock?.call();
    }
  }

  @override
  Future<TimeSyncMeasurement> measureTimeOffset() async {
    calls.add('probe');
    if (!firstProbe.isCompleted) firstProbe.complete();
    final result = await (onProbe?.call() ?? Future.value(_measurement()));
    lastTimeSyncMeasurement = result;
    return result;
  }

  @override
  Future<void> cancelTimeSynchronization() async {
    calls.add('cancel');
    await onCancel?.call();
  }
}

class _Ear extends Wearable implements SensorManager {
  factory _Ear(String deviceId, _Clock clock) =>
      _Ear._(deviceId, clock, WearableDisconnectNotifier());

  _Ear._(this.deviceId, this.clock, this.notifier)
      : super(name: 'OpenEarable', disconnectNotifier: notifier) {
    registerCapability<TimeSynchronizable>(clock);
  }
  @override
  final String deviceId;
  final _Clock clock;
  final WearableDisconnectNotifier notifier;
  final sensor = _Sensor();
  @override
  List<Sensor> get sensors => [sensor];
  @override
  Future<void> disconnect() async {}
}

class _Sensor extends Sensor<SensorDoubleValue> {
  _Sensor()
      : super(
          sensorName: 'IMU',
          chartTitle: 'IMU',
          shortChartTitle: 'IMU',
          timestampExponent: -6,
        );
  final listening = Completer<void>();
  late final controller = StreamController<SensorDoubleValue>.broadcast(
    sync: true,
    onListen: () {
      if (!listening.isCompleted) listening.complete();
    },
  );
  @override
  List<String> get axisNames => ['x'];
  @override
  List<String> get axisUnits => ['raw'];
  @override
  Stream<SensorDoubleValue> get sensorStream => controller.stream;
  void emit(int timestamp) => controller.add(
        SensorDoubleValue(values: const [1], timestamp: timestamp),
      );
}

class _Side implements StereoDevice {
  _Side(this.position);
  @override
  final Future<DevicePosition?> position;
  @override
  Future<StereoDevice?> get pairedDevice async => null;
  @override
  Future<void> pair(StereoDevice device) async {}
  @override
  Future<void> unpair() async {}
}

List<String> _csvRow(String line) {
  final fields = <String>[];
  var cell = StringBuffer();
  var quoted = false;
  for (var i = 0; i < line.length; i++) {
    final character = line[i];
    if (character == '"') {
      if (quoted && i + 1 < line.length && line[i + 1] == '"') {
        cell.write('"');
        i++;
      } else {
        quoted = !quoted;
      }
    } else if (character == ',' && !quoted) {
      fields.add(cell.toString());
      cell = StringBuffer();
    } else {
      cell.write(character);
    }
  }
  fields.add(cell.toString());
  return fields;
}
