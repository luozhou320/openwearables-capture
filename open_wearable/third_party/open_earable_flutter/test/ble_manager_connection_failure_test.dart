import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:open_earable_flutter/open_earable_flutter.dart';
import 'package:open_earable_flutter/src/managers/ble_manager.dart';
import 'package:universal_ble/universal_ble.dart';

DiscoveredDevice device() => DiscoveredDevice(
      id: 'test-ear',
      name: 'Test ear',
      manufacturerData: Uint8List(0),
      rssi: -40,
      serviceUuids: const [],
    );

Future<void> flushEvents() => Future<void>.delayed(Duration.zero);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => UniversalBle.queueType = QueueType.none);
  tearDown(() => UniversalBle.queueType = QueueType.global);

  test('native async rejection reaches caller and retry waits for cleanup',
      () async {
    final cleanupGate = Completer<void>();
    final platform = _Platform()
      ..rejectConnection = true
      ..cleanupGate = cleanupGate;
    UniversalBle.setInstance(platform);
    final manager = BleManager();
    addTearDown(manager.dispose);

    await expectLater(
      manager
          .connectToDevice(device(), () {})
          .timeout(const Duration(seconds: 1)),
      throwsA(isA<ConnectionException>()),
    );
    expect(platform.disconnectCalls, 1);
    platform.rejectConnection = false;
    final retry = manager.connectToDevice(device(), () {});
    await flushEvents();
    expect(platform.connectCalls, 1);
    cleanupGate.complete();
    expect((await retry).$1, isTrue);
    expect(platform.connectCalls, 2);
  });

  test('missing native callback ends the attempt and permits retry', () async {
    final platform = _Platform()..suppressConnectionEvent = true;
    UniversalBle.setInstance(platform);
    final manager =
        BleManager(connectionTimeout: const Duration(milliseconds: 40));
    addTearDown(manager.dispose);

    await expectLater(
      manager.connectToDevice(device(), () {}),
      throwsA(anyOf(isA<TimeoutException>(), isA<ConnectionException>())),
    );
    platform.suppressConnectionEvent = false;
    expect((await manager.connectToDevice(device(), () {})).$1, isTrue);
    expect(platform.disconnectCalls, 1);
  });

  test('late discovery after a timeout cannot finish the retry', () async {
    final oldDiscovery = Completer<List<BleService>>();
    final platform = _Platform()..discoveryGate = oldDiscovery;
    UniversalBle.setInstance(platform);
    final manager =
        BleManager(connectionTimeout: const Duration(milliseconds: 40));
    addTearDown(manager.dispose);

    await expectLater(
      manager.connectToDevice(device(), () {}),
      throwsA(isA<TimeoutException>()),
    );
    expect(manager.isConnected(device().id), isFalse);
    final newDiscovery = Completer<List<BleService>>();
    platform.discoveryGate = newDiscovery;
    var completed = false;
    final retry = manager.connectToDevice(device(), () {}).then((result) {
      completed = true;
      return result;
    });
    await flushEvents();
    oldDiscovery.complete([BleService('1800', [])]);
    await flushEvents();
    expect(completed, isFalse);
    final expected = [BleService('180f', [])];
    newDiscovery.complete(expected);
    expect((await retry).$2, expected);
  });
}

class _Platform extends UniversalBlePlatform {
  bool rejectConnection = false;
  bool suppressConnectionEvent = false;
  Completer<void>? cleanupGate;
  Completer<List<BleService>>? discoveryGate;
  int connectCalls = 0;
  int disconnectCalls = 0;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  @override
  Future<AvailabilityState> getBluetoothAvailabilityState() async =>
      AvailabilityState.poweredOn;

  @override
  Future<void> connect(String deviceId,
      {Duration? connectionTimeout,
      bool autoConnect = false,
      Object? platformConfig}) async {
    connectCalls++;
    if (rejectConnection) throw StateError('Native connection rejected');
    if (!suppressConnectionEvent) updateConnection(deviceId, true);
  }

  @override
  Future<BleConnectionState> getConnectionState(String deviceId) async =>
      BleConnectionState.connecting;

  @override
  Future<void> disconnect(String deviceId) async {
    disconnectCalls++;
    await cleanupGate?.future;
    updateConnection(deviceId, false);
  }

  @override
  Future<int> requestMtu(String deviceId, int expectedMtu) async => expectedMtu;

  @override
  Future<List<BleService>> discoverServices(
          String deviceId, bool withDescriptors) async =>
      discoveryGate == null ? [] : await discoveryGate!.future;

  @override
  Future<void> stopScan() async {}
}
