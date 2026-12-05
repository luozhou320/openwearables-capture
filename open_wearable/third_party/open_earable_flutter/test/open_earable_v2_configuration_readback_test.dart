import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:open_earable_flutter/open_earable_flutter.dart';
import 'package:open_earable_flutter/src/constants.dart';
import 'package:open_earable_flutter/src/managers/v2_sensor_handler.dart';

void main() {
  late _ConfigurationBle ble;
  late OpenEarableV2 wearable;
  late SensorConfigurationOpenEarableV2 imu;
  late SensorConfigurationOpenEarableV2 microphone;

  setUp(() {
    ble = _ConfigurationBle();
    imu = _config(0, 'IMU', stream: true);
    microphone = _config(2, 'Microphones', stream: false);
    wearable = OpenEarableV2(
      name: 'ear',
      disconnectNotifier: WearableDisconnectNotifier(),
      sensors: [],
      sensorConfigurations: [imu, microphone],
      bleManager: ble,
      discoveredDevice: DiscoveredDevice(
        id: 'ear',
        name: 'ear',
        manufacturerData: Uint8List(0),
        rssi: -40,
        serviceUuids: [],
      ),
    );
  });

  test('fresh snapshot preserves rates, stream flags, SD flags and off values',
      () async {
    final capability =
        wearable.requireCapability<SensorConfigurationReadback>();
    final first = await capability.readSensorConfigurations();
    expect(first[imu], _value(1, stream: true));
    expect(first[microphone], _value(2));
    ble.state = [0, 2, 3, 2, 1, 2];
    final second = await capability.readSensorConfigurations();
    expect(second[imu], _value(2, stream: true, record: true));
    expect(second[microphone], _value(1, record: true));
    expect(ble.reads, 2);
    expect(ble.writes, isEmpty);
    expect(second.clear, throwsUnsupportedError);
  });

  for (final data in <List<int>>[
    [],
    [0, 1],
    [0, 1, 1], // Missing microphone state.
    [0, 1, 1, 0, 2, 0], // Duplicate ID.
    [0, 1, 1, 99, 2, 0], // Unknown ID.
    [0, 9, 1, 2, 2, 0], // Unknown rate.
    [0, 1, 4, 2, 2, 0], // Reserved option bits.
    [0, 1, 1, 2, 2, 1], // Unsupported microphone streaming.
  ]) {
    test('invalid device snapshot $data is not silently treated as off',
        () async {
      ble.state = data;
      await expectLater(
        wearable.readSensorConfigurations(),
        throwsA(isA<FormatException>()),
      );
      expect(ble.writes, isEmpty);
    });
  }

  test('SD flag changes preserve sampling and BLE; untouched sensor stays off',
      () async {
    final before = await wearable.readSensorConfigurations();
    final current = before[imu]! as SensorConfigurationOpenEarableV2Value;
    final withSd = current.copyWith(
      options: {
        ...current.options,
        const RecordSensorConfigOption(),
      },
    );
    final actual = await wearable.applySensorConfigurations({imu: withSd});
    expect(
      ble.writes,
      [
        [0, 1, 3],
      ],
    );
    expect(actual[imu], _value(1, stream: true, record: true));
    expect(actual[microphone], _value(2));
    final withoutSd = withSd.copyWith(
      options: {
        for (final option in withSd.options)
          if (option is! RecordSensorConfigOption) option,
      },
    );
    await wearable.applySensorConfigurations({imu: withoutSd});
    expect(ble.writes.last, [0, 1, 1]);
  });

  test('write acknowledgement and matching actual readback are both awaited',
      () async {
    final nativeWrite = Completer<void>();
    ble.onWrite = (_) => nativeWrite.future;
    var returned = false;
    final applying = wearable.applySensorConfigurations({
      imu: _value(1, stream: true, record: true),
    }).then((value) {
      returned = true;
      return value;
    });
    await ble.firstWrite.future;
    expect(ble.reads, 0);
    expect(returned, isFalse);
    nativeWrite.complete();
    await ble.firstRead.future;
    // Native acknowledgement alone has not changed the reported state yet.
    expect(returned, isFalse);
    ble.state = [0, 1, 3, 2, 2, 0];
    final actual = await applying;
    expect(actual[imu], _value(1, stream: true, record: true));
    expect(ble.reads, greaterThanOrEqualTo(2));
  });

  test('nonmatching actual readback times out instead of claiming SD started',
      () async {
    ble.onWrite = (_) async {};
    await expectLater(
      wearable.applySensorConfigurations(
        {imu: _value(1, stream: true, record: true)},
        timeout: const Duration(milliseconds: 30),
      ),
      throwsA(isA<TimeoutException>()),
    );
    expect(
      ble.writes,
      [
        [0, 1, 3],
      ],
    );
    expect(ble.state, [0, 1, 1, 2, 2, 0]);
  });

  test('foreign ear configuration and unsupported batch fail before writes',
      () {
    final foreignImu = _config(0, 'IMU', stream: true);
    expect(
      () => wearable.applySensorConfigurations({foreignImu: _value(1)}),
      throwsArgumentError,
    );
    expect(
      () => wearable.applySensorConfigurations({
        imu: _value(1, stream: true, record: true),
        microphone: _value(2, stream: true),
      }),
      throwsArgumentError,
    );
    expect(ble.writes, isEmpty);
  });

  test('failed write is reported and a later request can retry', () async {
    ble.onWrite = (_) async => throw StateError('GATT rejected');
    await expectLater(
      wearable.applySensorConfigurations({imu: _value(1, record: true)}),
      throwsStateError,
    );
    expect(ble.reads, 0);
    ble.onWrite = null;
    await wearable.applySensorConfigurations({imu: _value(1, record: true)});
    expect(ble.state, [0, 1, 2, 2, 2, 0]);
  });

  test('concurrent acknowledged configuration requests execute in order',
      () async {
    final pending = Completer<void>();
    ble.onWrite = (bytes) async {
      if (ble.writes.length == 1) await pending.future;
      ble.accept(bytes);
    };
    final start = wearable.applySensorConfigurations({
      imu: _value(1, stream: true, record: true),
    });
    final stop = wearable.applySensorConfigurations({
      imu: _value(1, stream: true),
    });
    await ble.firstWrite.future;
    expect(
      ble.writes,
      [
        [0, 1, 3],
      ],
    );
    pending.complete();
    final results = await Future.wait([start, stop]);
    expect(results[0][imu], _value(1, stream: true, record: true));
    expect(results[1][imu], _value(1, stream: true));
    expect(
      ble.writes,
      [
        [0, 1, 3],
        [0, 1, 1],
      ],
    );
  });

  test('a fresh read leaves the live configuration subscription connected',
      () async {
    final live = <Map<SensorConfiguration, SensorConfigurationValue>>[];
    final subscription = wearable.sensorConfigurationStream.listen(live.add);
    await Future<void>.delayed(Duration.zero);
    final before = live.length;
    await wearable.readSensorConfigurations();
    ble.notifications.add([0, 1, 3, 2, 2, 0]);
    await Future<void>.delayed(Duration.zero);
    expect(live.length, before + 1);
    expect(live.last[imu], _value(1, stream: true, record: true));
    await subscription.cancel();
    await ble.notifications.close();
  });

  test('stop cannot overtake a native SD start that outlives its timeout',
      () async {
    final nativeStart = Completer<void>();
    ble.onWrite = (packet) async {
      if (packet[2] == 3) await nativeStart.future;
      ble.accept(packet);
    };
    await expectLater(
      wearable.applySensorConfigurations(
        {imu: _value(1, stream: true, record: true)},
        timeout: const Duration(milliseconds: 20),
      ),
      throwsA(isA<TimeoutException>()),
    );
    var stopped = false;
    final stop = wearable.applySensorConfigurations({
      imu: _value(1, stream: true),
    }).then((value) {
      stopped = true;
      return value;
    });
    await Future<void>.delayed(Duration.zero);
    expect(stopped, isFalse);
    expect(ble.writes, hasLength(1));
    expect(ble.reads, 0);
    nativeStart.complete();
    final actual = await stop;
    expect(actual[imu], _value(1, stream: true));
    expect(
      ble.writes,
      [
        [0, 1, 3],
        [0, 1, 1],
      ],
    );
    expect(ble.state, [0, 1, 1, 2, 2, 0]);
  });

  test('unresolved native write also blocks an empty apply readback', () async {
    final nativeStart = Completer<void>();
    ble.onWrite = (_) => nativeStart.future;
    await expectLater(
      wearable.applySensorConfigurations(
        {imu: _value(1, record: true)},
        timeout: const Duration(milliseconds: 20),
      ),
      throwsA(isA<TimeoutException>()),
    );
    await expectLater(
      wearable.applySensorConfigurations(
        {},
        timeout: const Duration(milliseconds: 20),
      ),
      throwsA(
        isA<TimeoutException>().having(
          (error) => error.message,
          'reason',
          contains('still pending'),
        ),
      ),
    );
    expect(ble.writes, hasLength(1));
    expect(ble.reads, 0);
    nativeStart.complete();
    await Future<void>.delayed(Duration.zero);
  });
}

SensorConfigurationOpenEarableV2 _config(
  int id,
  String name, {
  required bool stream,
}) {
  final values = <SensorConfigurationOpenEarableV2Value>[
    for (var index = 0; index < 3; index++) ...[
      _value(index),
      _value(index, record: true),
      if (stream) ...[
        _value(index, stream: true),
        _value(index, stream: true, record: true),
      ],
    ],
  ];
  return SensorConfigurationOpenEarableV2(
    name: name,
    sensorId: id,
    values: values,
    maxStreamingFreqIndex: stream ? 2 : 255,
    sensorHandler: _UnusedSensorHandler(),
    availableOptions: {
      const RecordSensorConfigOption(),
      if (stream) const StreamSensorConfigOption(),
    },
    offValue: values.first,
  );
}

SensorConfigurationOpenEarableV2Value _value(
  int index, {
  bool stream = false,
  bool record = false,
}) =>
    SensorConfigurationOpenEarableV2Value(
      frequencyIndex: index,
      frequencyHz: [25.0, 50.0, 100.0][index],
      options: {
        if (stream) const StreamSensorConfigOption(),
        if (record) const RecordSensorConfigOption(),
      },
    );

class _UnusedSensorHandler extends Fake implements V2SensorHandler {}

class _ConfigurationBle extends Fake implements BleGattManager {
  List<int> state = [0, 1, 1, 2, 2, 0];
  final writes = <List<int>>[];
  int reads = 0;
  final firstWrite = Completer<void>();
  final firstRead = Completer<void>();
  Future<void> Function(List<int>)? onWrite;
  final notifications = StreamController<List<int>>.broadcast();

  @override
  bool isConnected(String deviceId) => true;

  @override
  Future<List<int>> read({
    required String deviceId,
    required String serviceId,
    required String characteristicId,
  }) async {
    expect(serviceId, sensorServiceUuid);
    expect(characteristicId, sensorConfigStateCharacteristicUuid);
    reads++;
    if (!firstRead.isCompleted) firstRead.complete();
    return List.of(state);
  }

  void accept(List<int> packet) {
    final index = [for (var i = 0; i < state.length; i += 3) i]
        .firstWhere((index) => state[index] == packet[0]);
    state = [...state]..setRange(index, index + 3, packet);
  }

  @override
  Future<void> write({
    required String deviceId,
    required String serviceId,
    required String characteristicId,
    required List<int> byteData,
    bool withoutResponse = false,
  }) async {
    expect(serviceId, sensorServiceUuid);
    expect(characteristicId, sensorConfigurationV2CharacteristicUuid);
    expect(withoutResponse, isFalse);
    writes.add(List.of(byteData));
    if (!firstWrite.isCompleted) firstWrite.complete();
    if (onWrite != null) {
      await onWrite!(byteData);
    } else {
      accept(byteData);
    }
  }

  @override
  Future<Stream<List<int>>> subscribe({
    required String deviceId,
    required String serviceId,
    required String characteristicId,
  }) async {
    expect(characteristicId, sensorConfigStateCharacteristicUuid);
    return notifications.stream;
  }
}
