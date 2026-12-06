import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:open_earable_flutter/open_earable_flutter.dart';
import 'package:open_earable_flutter/src/managers/ble_manager.dart';
import 'package:universal_ble/universal_ble.dart';

DiscoveredDevice device(String id) => DiscoveredDevice(
      id: id,
      name: 'Test wearable',
      manufacturerData: Uint8List(0),
      rssi: -40,
      serviceUuids: const [],
    );

Future<void> flushEvents() => Future<void>.delayed(Duration.zero);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the platform disconnect reason is readable when the callback fires',
      () async {
    final platform = _Platform();
    UniversalBle.setInstance(platform);
    final manager = BleManager();
    addTearDown(manager.dispose);
    final reasons = <String?>[];
    await manager.connectToDevice(
      device('left'),
      () => reasons.add(manager.lastDisconnectReason('left')),
    );

    platform.updateConnection('left', false, 'Connection supervision timeout');
    await flushEvents();
    expect(reasons, ['Connection supervision timeout']);
  });

  test('adapter power-off reports a synthetic reason', () async {
    final platform = _Platform();
    UniversalBle.setInstance(platform);
    final manager = BleManager();
    addTearDown(manager.dispose);
    final reasons = <String?>[];
    await manager.connectToDevice(
      device('left'),
      () => reasons.add(manager.lastDisconnectReason('left')),
    );

    platform.updateAvailability(AvailabilityState.poweredOff);
    await flushEvents();
    expect(reasons, ['Bluetooth adapter powered off']);
  });

  test('the wearable exposes the reason to disconnect listeners', () async {
    final platform = _Platform();
    UniversalBle.setInstance(platform);
    final manager = WearableManager();
    manager.clearWearableFactories();
    manager.addWearableFactory(_Factory());
    addTearDown(manager.dispose);
    final left = await manager.connectToDevice(device('left'));
    String? seenByListener;
    left.addDisconnectListener(() => seenByListener = left.lastDisconnectReason);

    platform.updateConnection('left', false, 'GATT status 8');
    await flushEvents();
    expect(seenByListener, 'GATT status 8');
    expect(left.lastDisconnectReason, 'GATT status 8');
  });
}

class _Platform extends UniversalBlePlatform {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
  @override
  Future<AvailabilityState> getBluetoothAvailabilityState() async =>
      AvailabilityState.poweredOn;
  @override
  Future<void> connect(
    String deviceId, {
    Duration? connectionTimeout,
    bool autoConnect = false,
    Object? platformConfig,
  }) async {
    updateConnection(deviceId, true);
  }

  @override
  Future<BleConnectionState> getConnectionState(String deviceId) async =>
      BleConnectionState.disconnected;
  @override
  Future<void> disconnect(String deviceId) async {
    updateConnection(deviceId, false);
  }

  @override
  Future<int> requestMtu(String deviceId, int expectedMtu) async => expectedMtu;
  @override
  Future<List<BleService>> discoverServices(
    String deviceId,
    bool withDescriptors,
  ) async =>
      [];
  @override
  Future<void> setNotifiable(
    String deviceId,
    String service,
    String characteristic,
    BleInputProperty property,
  ) async {}
  @override
  Future<void> stopScan() async {}
}

class _Factory extends WearableFactory {
  @override
  Future<bool> matches(
    DiscoveredDevice device,
    List<BleService> services,
  ) async =>
      true;
  @override
  Future<Wearable> createFromDevice(
    DiscoveredDevice device, {
    Set<ConnectionOption> options = const {},
  }) async =>
      _Wearable(device.id, disconnectNotifier!);
}

class _Wearable extends Wearable {
  _Wearable(this.deviceId, WearableDisconnectNotifier notifier)
      : super(name: 'Test wearable', disconnectNotifier: notifier);
  @override
  final String deviceId;
  @override
  Future<void> disconnect() async {}
}
