import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_wearable/models/elastech_ble_diagnostic.dart';
import 'package:open_wearable/models/polar_sdk_controller.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:open_wearable/view_models/wearables_provider.dart';
import 'package:open_wearable/widgets/home_page_overview.dart';
import 'package:provider/provider.dart';

class _OverviewRecorder extends SensorRecorderProvider {
  _OverviewRecorder(this._ble, this._polar) : super(elastechBleInput: _ble) {
    _ble.addListener(notifyListeners);
  }

  final ElasTechBleDiagnosticController _ble;
  final PolarSdkController _polar;

  @override
  ElasTechBleDiagnosticController get elastechBleInput => _ble;

  @override
  PolarSdkController get polarSdk => _polar;

  @override
  void dispose() {
    _ble.removeListener(notifyListeners);
    super.dispose();
  }
}

void main() {
  testWidgets('empty Overview uses the shared Devices workflow',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final ble = ElasTechBleDiagnosticController();
    final polar = PolarSdkController();
    final recorder = _OverviewRecorder(ble, polar);
    addTearDown(ble.dispose);
    addTearDown(polar.dispose);
    addTearDown(recorder.dispose);
    var devicesRequested = 0;

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => WearablesProvider()),
          ChangeNotifierProvider<SensorRecorderProvider>.value(
            value: recorder,
          ),
        ],
        child: MaterialApp(
          home: OverviewPage(
            onDeviceSectionRequested: () => devicesRequested += 1,
            onSensorTabRequested: (_) {},
          ),
        ),
      ),
    );

    expect(find.text('No devices connected'), findsOneWidget);
    expect(find.text('Connected Devices (0)'), findsOneWidget);
    expect(find.text('Connect a device in Devices to begin.'), findsOneWidget);
    expect(find.text('Configure OpenEarable (optional)'), findsOneWidget);
    await tester.tap(find.text('Connect devices'));
    expect(devicesRequested, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('ready ElasTech is counted as a recordable connected device',
      (tester) async {
    final ble = ElasTechBleDiagnosticController()
      ..acceptEvent({
        'event': 'connecting',
        'connection_segment': 1,
        'device': 'TEST-BELT',
      })
      ..acceptEvent({
        'event': 'connection_state',
        'connection_segment': 1,
        'state': 2,
      });
    final polar = PolarSdkController();
    final recorder = _OverviewRecorder(ble, polar);
    addTearDown(ble.dispose);
    addTearDown(polar.dispose);
    addTearDown(recorder.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => WearablesProvider()),
          ChangeNotifierProvider<SensorRecorderProvider>.value(
            value: recorder,
          ),
        ],
        child: MaterialApp(
          home: OverviewPage(
            onDeviceSectionRequested: () {},
            onSensorTabRequested: (_) {},
          ),
        ),
      ),
    );

    expect(find.text('Setup required'), findsOneWidget);
    expect(find.text('Connected Devices (1)'), findsOneWidget);
    expect(find.text('Ready for capture'), findsNothing);

    ble.acceptEvent({
      'event': 'notification_ready',
      'connection_segment': 1,
      'ok': true,
    });
    await tester.pump();

    expect(find.text('Ready for capture'), findsOneWidget);
    expect(find.text('Connected Devices (1)'), findsOneWidget);
    expect(find.text('ElasTech'), findsOneWidget);
    expect(find.byIcon(Icons.air), findsOneWidget);
    expect(find.text('No devices connected'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 300));
  });

  testWidgets('Polar H10 alone is counted and marked ready', (tester) async {
    final ble = ElasTechBleDiagnosticController();
    final polar = PolarSdkController()
      ..acceptEvent({
        'event': 'connected',
        'device': 'TEST-H10',
        'connection_segment': 1,
      });
    final recorder = _OverviewRecorder(ble, polar);
    addTearDown(ble.dispose);
    addTearDown(polar.dispose);
    addTearDown(recorder.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => WearablesProvider()),
          ChangeNotifierProvider<SensorRecorderProvider>.value(
            value: recorder,
          ),
        ],
        child: MaterialApp(
          home: OverviewPage(
            onDeviceSectionRequested: () {},
            onSensorTabRequested: (_) {},
          ),
        ),
      ),
    );

    expect(find.text('Ready for capture'), findsOneWidget);
    expect(find.text('Connected Devices (1)'), findsOneWidget);
    expect(find.text('Polar H10'), findsOneWidget);
    expect(find.byIcon(Icons.monitor_heart_outlined), findsOneWidget);
    expect(find.text('No devices connected'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
