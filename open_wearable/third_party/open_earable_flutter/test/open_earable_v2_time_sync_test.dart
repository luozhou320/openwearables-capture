import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:open_earable_flutter/open_earable_flutter.dart';
import 'package:open_earable_flutter/src/constants.dart';

const _mappingUuid = '2e04cbf8-939d-4be5-823e-271838b75259';
const _rttUuid = '2e04cbf9-939d-4be5-823e-271838b75259';

void main() {
  test('four timestamps retain device processing and define offset direction',
      () {
    const sample = TimeSyncSample(
      sequence: 4,
      phoneSendUnixUs: 10000,
      deviceReceiveUs: 6200,
      deviceSendUs: 6500,
      phoneReceiveUnixUs: 10700,
      phoneSendMonotonicUs: 100,
      phoneReceiveMonotonicUs: 800,
    );
    expect(sample.roundTripUs, 700);
    expect(sample.deviceProcessingUs, 300);
    expect(sample.transportRoundTripUs, 400);
    expect(sample.phoneMinusDeviceOffsetUs, 4000);
    expect(sample.phoneWallClockChangeUs, 0);
    final result = TimeSyncMeasurement(
      deviceId: 'ear',
      startedUnixUs: 9900,
      completedUnixUs: 10800,
      probeOnly: true,
      success: true,
      offsetApplied: false,
      samples: [sample],
      selectedSample: sample,
    ).toJson();
    expect(result['conditional_half_rtt_us'], 200);
    expect(result['offset_direction'], 'phone_time_minus_device_time');
    expect(result['cross_device_accuracy_us'], isNull);
    expect(result['samples'], [sample.toJson()]);
  });

  group('OpenEarable time synchronization', () {
    late _FakeBle ble;
    late OpenEarableV2TimeSyncImp sync;

    setUp(() {
      ble = _FakeBle();
      sync = OpenEarableV2TimeSyncImp(
        bleManager: ble,
        deviceId: 'ear',
        operationTimeout: const Duration(milliseconds: 250),
        sampleInterval: Duration.zero,
      );
    });

    tearDown(() async {
      await sync.cancelTimeSynchronization();
      await ble.dispose();
    });

    test('starts false and measure-only records evidence without any write',
        () async {
      expect(sync.isTimeSynchronized, isFalse);
      final measurement = await sync.measureTimeOffset();
      expect(measurement.success, isTrue);
      expect(measurement.probeOnly, isTrue);
      expect(measurement.offsetApplied, isFalse);
      expect(measurement.samples, hasLength(7));
      expect(measurement.selectedSample, isNotNull);
      expect(
        measurement.selectedSample!.phoneMinusDeviceOffsetUs,
        closeTo(500000, 20000),
      );
      expect(sync.lastTimeSyncMeasurement, same(measurement));
      expect(sync.isTimeSynchronized, isFalse);
      expect(ble.mappingOffsets, isEmpty);
      expect(ble.activeListeners, 0);
    });

    test('concurrent sync calls coalesce and only acknowledged write sets true',
        () async {
      final first = sync.synchronizeTime();
      final second = sync.synchronizeTime();
      expect(identical(first, second), isTrue);
      await Future.wait([first, second]);
      expect(ble.rttWrites, 7);
      expect(ble.mappingOffsets, hasLength(1));
      expect(sync.isTimeSynchronized, isTrue);
      expect(sync.lastTimeSyncMeasurement!.offsetApplied, isTrue);
    });

    test('recording lock rejects writes, retains status and allows probes',
        () async {
      await sync.synchronizeTime();
      await sync.setTimeSyncWritesAllowed(false);
      expect(sync.timeSyncWritesAllowed, isFalse);
      await expectLater(sync.synchronizeTime(), throwsStateError);
      expect(sync.isTimeSynchronized, isTrue);
      final result = await sync.measureTimeOffset();
      expect(result.probeOnly, isTrue);
      expect(result.offsetApplied, isFalse);
      expect(ble.mappingOffsets, hasLength(1));
      expect(sync.isTimeSynchronized, isTrue);
      await sync.setTimeSyncWritesAllowed(true);
      await sync.synchronizeTime();
      expect(ble.mappingOffsets, hasLength(2));
    });

    test('concurrent measure-only operations use serial subscriptions',
        () async {
      await Future.wait([sync.measureTimeOffset(), sync.measureTimeOffset()]);
      expect(ble.rttWrites, 14);
      expect(ble.maxActiveListeners, 1);
      expect(ble.activeListeners, 0);
    });

    test('missing response times out and releases notifications', () async {
      ble.answerRequests = false;
      await expectLater(
        sync.synchronizeTime(),
        throwsA(isA<TimeoutException>()),
      );
      expect(sync.lastTimeSyncMeasurement!.success, isFalse);
      expect(sync.lastTimeSyncMeasurement!.error, contains('TimeoutException'));
      expect(sync.isTimeSynchronized, isFalse);
      expect(ble.activeListeners, 0);
      expect(ble.mappingOffsets, isEmpty);
    });

    test('malformed notification rejects promptly with no clock write',
        () async {
      ble.onRequest = (_) async => ble.emit([1, 1]);
      await expectLater(sync.synchronizeTime(), throwsA(isA<ArgumentError>()));
      expect(sync.lastTimeSyncMeasurement!.success, isFalse);
      expect(ble.activeListeners, 0);
      expect(ble.mappingOffsets, isEmpty);
    });

    test('stale and duplicate packets cannot satisfy a new request', () async {
      Uint8List? previous;
      ble.onRequest = (request) async {
        if (previous != null) ble.emit(previous!);
        final reply = ble.replyFor(request);
        ble.emit(reply);
        ble.emit(reply);
        previous = reply;
      };
      final result = await sync.measureTimeOffset();
      expect(result.samples.map((item) => item.sequence).toSet(), hasLength(7));
      expect(ble.rttWrites, 7);
      expect(ble.mappingOffsets, isEmpty);
    });

    test('failed mapping write never reports synchronized', () async {
      ble.onMapping = () async => throw StateError('GATT write failed');
      await expectLater(sync.synchronizeTime(), throwsStateError);
      expect(sync.isTimeSynchronized, isFalse);
      expect(sync.lastTimeSyncMeasurement!.offsetApplied, isFalse);
      expect(sync.lastTimeSyncMeasurement!.clockWriteOutcomeUnknown, isTrue);
      expect(ble.activeListeners, 0);
    });

    test('cancellation stops pending and queued operations before offset write',
        () async {
      ble.answerRequests = false;
      final active = expectLater(sync.synchronizeTime(), throwsStateError);
      final queued = expectLater(sync.measureTimeOffset(), throwsStateError);
      await ble.firstRequest.future;
      await sync.setTimeSyncWritesAllowed(false);
      await Future.wait([active, queued]);
      expect(ble.mappingOffsets, isEmpty);
      expect(ble.activeListeners, 0);
      ble.answerRequests = true;
      await sync.measureTimeOffset();
      expect(ble.mappingOffsets, isEmpty);
    });

    test('recording lock waits for a submitted native clock write to settle',
        () async {
      final nativeWrite = Completer<void>();
      ble.onMapping = () => nativeWrite.future;
      final active = expectLater(sync.synchronizeTime(), throwsStateError);
      await ble.firstMapping.future;
      var locked = false;
      final lock =
          sync.setTimeSyncWritesAllowed(false).then((_) => locked = true);
      await Future<void>.delayed(Duration.zero);
      expect(locked, isFalse);
      nativeWrite.complete();
      await lock;
      await active;
      expect(locked, isTrue);
      expect(sync.isTimeSynchronized, isFalse);
    });

    test('disconnect invalidates a previously successful mapping', () async {
      await sync.synchronizeTime();
      ble.connected = false;
      expect(sync.isTimeSynchronized, isFalse);
      sync.resetTimeSynchronization();
      ble.connected = true;
      expect(sync.isTimeSynchronized, isFalse);
      expect(sync.lastTimeSyncMeasurement, isNull);
    });

    test('wall clock step between requests fails instead of writing old offset',
        () async {
      var wallStepUs = 0;
      sync = OpenEarableV2TimeSyncImp(
        bleManager: ble,
        deviceId: 'ear',
        sampleInterval: Duration.zero,
        unixNowUs: () => DateTime.now().microsecondsSinceEpoch + wallStepUs,
      );
      ble.onRequest = (request) async {
        ble.emit(ble.replyFor(request));
        wallStepUs = 1000000;
      };
      await expectLater(sync.synchronizeTime(), throwsStateError);
      expect(
        sync.lastTimeSyncMeasurement!.error,
        contains('wall clock changed'),
      );
      expect(ble.mappingOffsets, isEmpty);
    });

    test('late native subscription is released after timeout', () async {
      final setup = Completer<void>();
      ble.subscriptionSetup = setup.future;
      await expectLater(
        sync.measureTimeOffset(),
        throwsA(isA<TimeoutException>()),
      );
      expect(ble.activeListeners, 0);
      setup.complete();
      await Future<void>.delayed(Duration.zero);
      expect(ble.activeListeners, 0);
      expect(ble.mappingOffsets, isEmpty);
    });

    test('fresh SD state prevents rewriting an ongoing file on reconnect',
        () async {
      ble.configuration = [0, 2, 1, 2, 8, 2];
      await sync.synchronizeTime();
      final result = sync.lastTimeSyncMeasurement!;
      expect(result.success, isTrue);
      expect(result.probeOnly, isTrue);
      expect(result.offsetApplied, isFalse);
      expect(result.clockWriteSkippedReason, 'sd_recording_active');
      expect(
        result.toJson()['clock_write_skipped_reason'],
        'sd_recording_active',
      );
      expect(result.samples, hasLength(7));
      expect(sync.isTimeSynchronized, isFalse);
      expect(ble.configurationReads, 1);
      expect(ble.mappingOffsets, isEmpty);
      expect(ble.activeListeners, 0);
    });

    test(
        'SD skip retains an earlier acknowledged mapping without another write',
        () async {
      await sync.synchronizeTime();
      ble.configuration = [0, 2, 3, 2, 8, 0];
      await sync.synchronizeTime();
      expect(sync.isTimeSynchronized, isTrue);
      expect(sync.lastTimeSyncMeasurement!.offsetApplied, isFalse);
      expect(ble.mappingOffsets, hasLength(1));
      expect(ble.configurationReads, 2);
    });

    test('SD state is checked after the last RTT request', () async {
      ble.onRequest = (request) async {
        ble.emit(ble.replyFor(request));
        if (ble.rttWrites == 7) ble.configuration = [0, 2, 2, 2, 8, 0];
      };
      await sync.synchronizeTime();
      expect(ble.mappingOffsets, isEmpty);
      expect(
        sync.lastTimeSyncMeasurement!.clockWriteSkippedReason,
        'sd_recording_active',
      );
    });

    test('unknown SD state fails closed and retains the failure reason',
        () async {
      ble.onConfigurationRead =
          () async => throw StateError('GATT read failed');
      await expectLater(sync.synchronizeTime(), throwsStateError);
      expect(sync.isTimeSynchronized, isFalse);
      expect(sync.lastTimeSyncMeasurement!.success, isFalse);
      expect(
        sync.lastTimeSyncMeasurement!.error,
        contains('SD recording state'),
      );
      expect(sync.lastTimeSyncMeasurement!.error, contains('GATT read failed'));
      expect(ble.mappingOffsets, isEmpty);
    });

    for (final bytes in <List<int>>[
      [],
      [0, 2],
      [0, 2, 0, 0, 2, 0],
      [0, 2, 4],
    ]) {
      test('malformed SD state $bytes prevents offset write', () async {
        ble.configuration = bytes;
        await expectLater(sync.synchronizeTime(), throwsStateError);
        expect(ble.mappingOffsets, isEmpty);
        expect(
          sync.lastTimeSyncMeasurement!.error,
          contains('SD recording state'),
        );
      });
    }

    test('missing reported sensor cannot be interpreted as SD idle', () async {
      sync = OpenEarableV2TimeSyncImp(
        bleManager: ble,
        deviceId: 'ear',
        sampleInterval: Duration.zero,
        expectedSensorIds: {0, 2},
      );
      ble.configuration = [0, 2, 0];
      await expectLater(sync.synchronizeTime(), throwsStateError);
      expect(ble.mappingOffsets, isEmpty);
      expect(sync.lastTimeSyncMeasurement!.error, contains('Incomplete'));
    });

    test('measure-only does not depend on SD state readback', () async {
      ble.configuration = [0, 2, 3, 2, 8, 2];
      ble.onConfigurationRead = () async => throw StateError('Unavailable');
      await sync.setTimeSyncWritesAllowed(false);
      final result = await sync.measureTimeOffset();
      expect(result.success, isTrue);
      expect(result.probeOnly, isTrue);
      expect(ble.configurationReads, 0);
      expect(ble.mappingOffsets, isEmpty);
    });

    test('late SD status response cannot write after timeout', () async {
      final status = Completer<List<int>>();
      ble.onConfigurationRead = () => status.future;
      await expectLater(
        sync.synchronizeTime(),
        throwsA(
          anyOf(
            isA<TimeoutException>(),
            isA<StateError>(),
          ),
        ),
      );
      status.complete([0, 2, 0, 2, 8, 0]);
      await Future<void>.delayed(Duration.zero);
      expect(sync.lastTimeSyncMeasurement!.success, isFalse);
      expect(ble.mappingOffsets, isEmpty);
      expect(ble.activeListeners, 0);
    });

    test('recording lock cancels a pending SD check before offset submission',
        () async {
      final status = Completer<List<int>>();
      ble.onConfigurationRead = () => status.future;
      final active = expectLater(sync.synchronizeTime(), throwsStateError);
      await ble.firstConfigurationRead.future;
      await sync.setTimeSyncWritesAllowed(false);
      status.complete([0, 2, 0, 2, 8, 0]);
      await active;
      expect(ble.mappingOffsets, isEmpty);
      expect(sync.isTimeSynchronized, isFalse);
      expect(ble.activeListeners, 0);
    });
  });
}

class _FakeBle implements BleGattManager {
  bool connected = true;
  bool answerRequests = true;
  int rttWrites = 0;
  int activeListeners = 0;
  int maxActiveListeners = 0;
  int deviceOffsetUs = -500000;
  final mappingOffsets = <int>[];
  final firstRequest = Completer<void>();
  final firstMapping = Completer<void>();
  Future<void>? subscriptionSetup;
  Future<void> Function(Uint8List)? onRequest;
  Future<void> Function()? onMapping;
  List<int> configuration = [0, 2, 0, 2, 8, 0];
  int configurationReads = 0;
  final firstConfigurationRead = Completer<void>();
  Future<List<int>> Function()? onConfigurationRead;
  late final _controller = StreamController<List<int>>.broadcast(
    sync: true,
    onListen: () {
      activeListeners++;
      if (activeListeners > maxActiveListeners) {
        maxActiveListeners = activeListeners;
      }
    },
    onCancel: () => activeListeners--,
  );

  Uint8List replyFor(Uint8List request) {
    final data = ByteData.sublistView(Uint8List.fromList(request));
    final t1 = data.getUint64(4, Endian.little);
    data.setUint8(1, 1);
    data.setUint64(12, t1 + deviceOffsetUs, Endian.little);
    data.setUint64(20, t1 + deviceOffsetUs, Endian.little);
    return data.buffer.asUint8List();
  }

  void emit(List<int> data) => _controller.add(data);

  Future<void> dispose() => _controller.close();

  @override
  Future<List<int>> read({
    required String deviceId,
    required String serviceId,
    required String characteristicId,
  }) async {
    expect(serviceId, sensorServiceUuid);
    expect(characteristicId, sensorConfigStateCharacteristicUuid);
    configurationReads++;
    if (!firstConfigurationRead.isCompleted) firstConfigurationRead.complete();
    return onConfigurationRead == null
        ? List<int>.of(configuration)
        : await onConfigurationRead!();
  }

  @override
  Future<void> write({
    required String deviceId,
    required String serviceId,
    required String characteristicId,
    required List<int> byteData,
    bool withoutResponse = false,
  }) async {
    expect(withoutResponse, isFalse);
    if (characteristicId == _rttUuid) {
      rttWrites++;
      if (!firstRequest.isCompleted) firstRequest.complete();
      final request = Uint8List.fromList(byteData);
      if (onRequest != null) {
        await onRequest!(request);
      } else if (answerRequests) {
        emit(replyFor(request));
      }
    } else if (characteristicId == _mappingUuid) {
      final data = ByteData.sublistView(Uint8List.fromList(byteData));
      final offset = data.getInt64(0, Endian.little);
      mappingOffsets.add(offset);
      if (!firstMapping.isCompleted) firstMapping.complete();
      await onMapping?.call();
      deviceOffsetUs += offset;
    } else {
      throw StateError('Unexpected characteristic $characteristicId');
    }
  }

  @override
  Future<Stream<List<int>>> subscribe({
    required String deviceId,
    required String serviceId,
    required String characteristicId,
  }) async {
    expect(characteristicId, _rttUuid);
    await subscriptionSetup;
    return _controller.stream;
  }

  @override
  bool isConnected(String deviceId) => connected;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
