import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:open_wearable/models/elastech_ble_diagnostic.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:open_wearable/view_models/wearables_provider.dart';
import 'package:open_wearable/widgets/devices/capture_device_pages.dart';
import 'package:open_wearable/widgets/devices/devices_page.dart';
import 'package:open_wearable/widgets/devices/elastech_ble_diagnostic_page.dart';
import 'package:provider/provider.dart';

class _AndroidRecorder extends SensorRecorderProvider {
  _AndroidRecorder(this._ble, {this.locked = false})
      : super(elastechBleInput: _ble);

  final ElasTechBleDiagnosticController _ble;
  final bool locked;

  @override
  ElasTechBleDiagnosticController get elastechBleInput => _ble;

  @override
  bool get isRecordingLocked => locked;
}

void main() {
  testWidgets('all three device entries work without connected earbuds',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 840);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, __) => const DevicesPage()),
        GoRoute(
          path: elastechDevicePath,
          builder: (_, __) => const ElasTechDevicePage(),
        ),
        GoRoute(
          path: polarH10DevicePath,
          builder: (_, __) => const PolarH10DevicePage(),
        ),
        GoRoute(
          path: elastechBleDiagnosticPath,
          builder: (_, __) => const ElasTechBleDiagnosticPage(),
        ),
      ],
    );
    addTearDown(router.dispose);
    final ble = ElasTechBleDiagnosticController();
    final recorder = _AndroidRecorder(ble);
    addTearDown(ble.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => WearablesProvider()),
          ChangeNotifierProvider<SensorRecorderProvider>.value(
            value: recorder,
          ),
          ChangeNotifierProvider<ElasTechBleDiagnosticController>.value(
            value: ble,
          ),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('OpenEarable'), findsOneWidget);
    expect(find.text('ElasTech'), findsOneWidget);
    expect(find.byIcon(Icons.air), findsOneWidget);
    expect(find.text('Polar H10'), findsOneWidget);
    await tester.tap(find.text('ElasTech'));
    await tester.pumpAndSettle();
    expect(find.text('Connect ElasTech'), findsOneWidget);
    expect(find.textContaining('Smart-H'), findsNothing);
    router.pop();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Polar H10'));
    await tester.pumpAndSettle();
    expect(find.text('Connect Polar H10'), findsOneWidget);
    recorder.polarSdk.acceptEvent({
      'event': 'found',
      'device': 'TEST-H10',
      'name': 'Polar H10 TEST',
      'rssi': -40,
      'connectable': true,
    });
    await tester.pump();
    expect(find.text('Polar H10 TEST'), findsNothing);
    expect(find.text('Connect Polar H10'), findsOneWidget);
    expect(find.text('Record raw ECG and acceleration'), findsOneWidget);
    router.pop();
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('large Devices grid keeps exactly three device-type entries',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 900);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final ble = ElasTechBleDiagnosticController();
    final recorder = _AndroidRecorder(ble);
    addTearDown(recorder.dispose);
    addTearDown(ble.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => WearablesProvider()),
          ChangeNotifierProvider<SensorRecorderProvider>.value(
            value: recorder,
          ),
          ChangeNotifierProvider<ElasTechBleDiagnosticController>.value(
            value: ble,
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: const DevicesPage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('OpenEarable'), findsOneWidget);
    expect(find.text('ElasTech'), findsOneWidget);
    expect(find.text('Polar H10'), findsOneWidget);
    expect(find.text('Connect Device'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('both devices expose the same connecting and cancel actions',
      (tester) async {
    final ble = ElasTechBleDiagnosticController()
      ..acceptEvent({
        'event': 'connecting',
        'connection_segment': 1,
        'device': 'TEST-SMART-H',
      });
    final recorder = _AndroidRecorder(ble);
    addTearDown(recorder.dispose);
    addTearDown(ble.dispose);
    recorder.polarSdk.acceptEvent({'event': 'scan_started'});

    Widget page(Widget child) => MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => WearablesProvider()),
            ChangeNotifierProvider<SensorRecorderProvider>.value(
              value: recorder,
            ),
            ChangeNotifierProvider<ElasTechBleDiagnosticController>.value(
              value: ble,
            ),
          ],
          child: MaterialApp(home: child),
        );

    await tester.pumpWidget(page(const ElasTechDevicePage()));
    await tester.pump();
    // Connecting shows in both the status pill and the disabled action.
    expect(find.text('Connecting…'), findsNWidgets(2));
    expect(find.text('Cancel'), findsOneWidget);
    expect(find.text('Connect ElasTech'), findsNothing);

    await tester.pumpWidget(page(const PolarH10DevicePage()));
    await tester.pump();
    expect(find.text('Connecting…'), findsOneWidget);
    // The pill and the status line both report the scan state.
    expect(find.text('Scanning…'), findsNWidgets(2));
    expect(find.text('Cancel'), findsOneWidget);
    expect(find.text('Connect Polar H10'), findsNothing);
    expect(find.text('Disconnect Polar H10'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 300));
  });

  testWidgets('Polar page separates recording options and shows compact data',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 1100);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final ble = ElasTechBleDiagnosticController();
    final recorder = _AndroidRecorder(ble, locked: true);
    addTearDown(ble.dispose);
    addTearDown(recorder.dispose);
    recorder.polarSdk
      ..acceptEvent({
        'event': 'connected',
        'device': 'TEST-H10',
        'connection_segment': 1,
      })
      ..acceptEvent({
        'event': 'battery',
        'battery': 91,
      })
      ..acceptEvent({
        'event': 'time_set',
        'ok': true,
      })
      ..acceptEvent({
        'event': 'hr',
        'samples': [
          {
            'bpm': 72,
            'rr_ms': [833],
            'contact': true,
            'contact_supported': true,
          },
        ],
      });

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => WearablesProvider()),
          ChangeNotifierProvider<SensorRecorderProvider>.value(
            value: recorder,
          ),
        ],
        child: const MaterialApp(home: PolarH10DevicePage()),
      ),
    );
    await tester.pump();

    expect(find.text('Recording options'), findsOneWidget);
    expect(find.text('Record raw ECG and acceleration'), findsOneWidget);
    expect(
      tester
          .widget<SwitchListTile>(
            find.widgetWithText(
              SwitchListTile,
              'Record raw ECG and acceleration',
            ),
          )
          .onChanged,
      isNull,
    );
    expect(find.text('Battery: 91%'), findsOneWidget);
    expect(find.text('Device clock set'), findsOneWidget);
    expect(find.text('Connect Polar H10'), findsNothing);
    final disconnect = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, 'Disconnect Polar H10'),
    );
    expect(disconnect.onPressed, isNull);
    expect(find.text('Heart rate: 72 bpm'), findsOneWidget);
    expect(find.text('RR interval: 833 ms'), findsOneWidget);
    expect(find.text('Receiving'), findsOneWidget);
    expect(find.byType(LineChart), findsNothing);
    expect(find.text('RR interval trend'), findsNothing);
    expect(find.text('Set participant'), findsNothing);
    expect(find.text('Avg · 60 s'), findsNothing);
    expect(find.text('Time in zones · 60 s'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('formal recording locks the shared belt connection',
      (tester) async {
    final ble = ElasTechBleDiagnosticController()
      ..acceptEvent({
        'event': 'connecting',
        'connection_segment': 1,
        'device': 'TEST-SMART-H',
      })
      ..acceptEvent({
        'event': 'connection_state',
        'connection_segment': 1,
        'state': 2,
      })
      ..acceptEvent({
        'event': 'notification_ready',
        'connection_segment': 1,
        'ok': true,
      });
    final recorder = _AndroidRecorder(ble, locked: true);
    addTearDown(recorder.dispose);
    addTearDown(ble.dispose);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<SensorRecorderProvider>.value(
            value: recorder,
          ),
          ChangeNotifierProvider<ElasTechBleDiagnosticController>.value(
            value: ble,
          ),
        ],
        child: const MaterialApp(home: ElasTechDevicePage()),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    final disconnect = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, 'Disconnect ElasTech'),
    );
    expect(disconnect.onPressed, isNull);
    expect(find.text('Latest raw value'), findsOneWidget);
    expect(find.text('Respiratory rate'), findsOneWidget);
    expect(find.text('Raw waveform · last 50 s'), findsNothing);
    expect(find.text('Full screen'), findsNothing);
    expect(find.text('Mean receive rate'), findsNothing);
    expect(find.text('Pause charts'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
