import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_earable_flutter/open_earable_flutter.dart';
import 'package:open_wearable/models/capture_telemetry.dart';
import 'package:open_wearable/models/polar_sdk_controller.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/research_dashboard.dart';

void main() {
  testWidgets(
      'SD ears without BLE samples do not masquerade as missing phone input',
      (tester) async {
    final polar = PolarSdkController();
    final telemetry = CaptureTelemetry();
    telemetry.synchronization.expect('polar:HR', 'H10 HR');
    telemetry.synchronization.received('polar:HR', telemetry.nowUs);
    addTearDown(polar.dispose);
    addTearDown(telemetry.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [
              ResearchDashboard(
                polar: polar,
                telemetry: telemetry,
                wearables: [_Ear()],
                recording: true,
                busy: false,
                demo: false,
                onDemoChanged: (_) {},
                beltEnabled: false,
                beltStatus: null,
                usesEarableSdStorage: true,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Storage: OpenEarable on SD; ElasTech and Polar H10 on phone.',
      ),
      findsOneWidget,
    );
    expect(
      find.textContaining('Storage: earbud SD · no BLE preview samples'),
      findsOneWidget,
    );
    expect(find.text('Phone inputs receiving'), findsOneWidget);
    expect(find.textContaining('Waiting for data'), findsNothing);
    expect(find.textContaining('Microphone: no data'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('SD dashboard reflects co-recorded external tracheal audio',
      (tester) async {
    final polar = PolarSdkController();
    final telemetry = CaptureTelemetry();
    telemetry.synchronization.expect('polar:HR', 'H10 HR');
    telemetry.synchronization.expect('audio', 'Audio');
    telemetry.synchronization.received('polar:HR', telemetry.nowUs);
    telemetry.synchronization.received('audio', telemetry.nowUs);
    addTearDown(polar.dispose);
    addTearDown(telemetry.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [
              ResearchDashboard(
                polar: polar,
                telemetry: telemetry,
                wearables: [_Ear()],
                recording: true,
                busy: false,
                demo: false,
                onDemoChanged: (_) {},
                beltEnabled: false,
                beltStatus: null,
                usesEarableSdStorage: true,
                recordPhoneAudio: true,
                audioInputLabel: 'DJI Mic Mobile Receiver',
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Storage: OpenEarable on SD; ElasTech, Polar H10, and Audio on phone.',
      ),
      findsOneWidget,
    );
    expect(find.text('External / Phone Audio'), findsOneWidget);
    expect(
      find.text('Enabled · DJI Mic Mobile Receiver (48 kHz WAV)'),
      findsOneWidget,
    );
    expect(find.text('Phone inputs receiving'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

class _Ear extends Wearable implements StereoDevice {
  _Ear()
      : super(
          name: 'OpenEarable-L',
          disconnectNotifier: WearableDisconnectNotifier(),
        );
  @override
  String get deviceId => 'test-ear';
  @override
  Future<void> disconnect() async {}
  @override
  Future<DevicePosition?> get position async => DevicePosition.left;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
