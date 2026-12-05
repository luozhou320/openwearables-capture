import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:open_earable_flutter/open_earable_flutter.dart';
import 'package:open_wearable/models/connect_devices_scan_session.dart';
import 'package:open_wearable/models/elastech_ble_diagnostic.dart';
import 'package:open_wearable/models/logger.dart';
import 'package:open_wearable/models/wearable_connector.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:open_wearable/view_models/wearables_provider.dart';
import 'package:open_wearable/widgets/devices/connect_devices_page.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeRecorder extends SensorRecorderProvider {
  _FakeRecorder(this._ble) : super(elastechBleInput: _ble);

  final ElasTechBleDiagnosticController _ble;

  @override
  ElasTechBleDiagnosticController get elastechBleInput => _ble;

  @override
  bool get isRecordingLocked => false;
}

class _FakeEarable implements Wearable {
  _FakeEarable(this.deviceId);

  @override
  final String deviceId;

  int disconnectCalls = 0;

  @override
  String get name => 'OpenEarable-TEST';

  @override
  Future<void> disconnect() async {
    disconnectCalls++;
  }

  @override
  Stream<List<Type>> get capabilityRegistered => const Stream.empty();

  @override
  bool hasCapability<T>() => false;

  @override
  void addDisconnectListener(VoidCallback listener) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeConnector extends WearableConnector {
  _FakeConnector() : super(null);

  final List<String> connectedIds = [];

  @override
  Future<Wearable> connect(
    DiscoveredDevice device, {
    Set<ConnectionOption> options = const {},
  }) async {
    connectedIds.add(device.id);
    return _FakeEarable(device.id);
  }
}

DiscoveredDevice _discovered(String id) => DiscoveredDevice(
      id: id,
      name: 'OpenEarable-F1',
      manufacturerData: Uint8List(0),
      rssi: -60,
      serviceUuids: const [],
    );

void main() {
  late ConnectDevicesScanSnapshot originalSnapshot;

  setUpAll(() => initLogger(Logger(level: Level.off)));

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    originalSnapshot = ConnectDevicesScanSession.snapshot;
  });

  tearDown(() {
    ConnectDevicesScanSession.notifier.value = originalSnapshot;
  });

  Future<WearablesProvider> pumpHub(
    WidgetTester tester, {
    WearablesProvider? wearables,
    _FakeRecorder? recorder,
    _FakeConnector? connector,
  }) async {
    // Tall viewport so all three device cards are laid out at once.
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 1600);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final ble = ElasTechBleDiagnosticController();
    final effectiveRecorder = recorder ?? _FakeRecorder(ble);
    final effectiveWearables = wearables ?? WearablesProvider();
    addTearDown(effectiveWearables.dispose);
    addTearDown(effectiveRecorder.dispose);
    addTearDown(ble.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<WearablesProvider>.value(
            value: effectiveWearables,
          ),
          ChangeNotifierProvider<SensorRecorderProvider>.value(
            value: effectiveRecorder,
          ),
          Provider<WearableConnector>.value(
            value: connector ?? _FakeConnector(),
          ),
        ],
        child: const MaterialApp(home: ConnectDevicesPage()),
      ),
    );
    await tester.pump();
    return effectiveWearables;
  }

  testWidgets('the OpenEarable card offers the same one-tap Connect action',
      (tester) async {
    await pumpHub(tester);

    // 'OpenEarable' also appears on the manual filter chip, so the card is
    // identified by its Connect action and status pill instead.
    expect(find.text('Connect OpenEarable'), findsOneWidget);
    // Status pill and status text line both show the state.
    expect(find.text('Not connected'), findsNWidgets(2));
    expect(find.text('0/2'), findsOneWidget);
    // ElasTech and Polar H10 connect on their own pages, not here.
    expect(find.text('ElasTech'), findsNothing);
    expect(find.text('Polar H10'), findsNothing);
    expect(find.text('Sensor settings'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'OpenEarable auto connect picks a discovered earbud and ends cleanly',
      (tester) async {
    final connector = _FakeConnector();
    await pumpHub(tester, connector: connector);

    // Simulate an active scan that already surfaced one earbud.
    ConnectDevicesScanSession.notifier.value = ConnectDevicesScanSnapshot(
      isScanning: true,
      lastScanStartedAt: DateTime.now(),
      discoveredDevices: [_discovered('DEV-1')],
    );
    await tester.pump();

    await tester.tap(find.text('Connect OpenEarable'));
    await tester.pump();
    await tester.pump();

    expect(connector.connectedIds, contains('DEV-1'));

    // The scan ending without a second candidate ends the run cleanly.
    ConnectDevicesScanSession.notifier.value = ConnectDevicesScanSnapshot(
      isScanning: false,
      lastScanStartedAt: DateTime.now(),
      discoveredDevices: const [],
    );
    await tester.pump();
    expect(find.text('Connect OpenEarable'), findsOneWidget);
    expect(find.text('Cancel'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'two connected earbuds show green state and Disconnect removes both',
      (tester) async {
    final left = _FakeEarable('EAR-L');
    final right = _FakeEarable('EAR-R');
    await pumpHub(
      tester,
      wearables: WearablesProvider()
        ..addWearable(left)
        ..addWearable(right),
    );

    expect(find.text('2/2'), findsOneWidget);
    expect(find.text('Connected'), findsWidgets);
    expect(find.text('Disconnect OpenEarable'), findsOneWidget);
    expect(find.text('Sensor settings'), findsOneWidget);

    await tester.tap(find.text('Disconnect OpenEarable'));
    await tester.pump();
    await tester.pump();

    expect(left.disconnectCalls, 1);
    expect(right.disconnectCalls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Cancel during automatic connect stops without disconnecting',
      (tester) async {
    final connector = _FakeConnector();
    await pumpHub(tester, connector: connector);

    // Scanning with no matching device around.
    ConnectDevicesScanSession.notifier.value = ConnectDevicesScanSnapshot(
      isScanning: true,
      lastScanStartedAt: DateTime.now(),
      discoveredDevices: const [],
    );
    await tester.pump();

    await tester.tap(find.text('Connect OpenEarable'));
    await tester.pump();
    expect(find.text('Cancel'), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await tester.pump();
    expect(find.text('Connect OpenEarable'), findsOneWidget);
    expect(connector.connectedIds, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
