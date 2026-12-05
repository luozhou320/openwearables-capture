import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_wearable/models/elastech_ble_diagnostic.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:open_wearable/widgets/devices/elastech_ble_diagnostic_page.dart';
import 'package:provider/provider.dart';

void main() {
  Widget app(ElasTechBleDiagnosticController controller) => MultiProvider(
        providers: [
          ChangeNotifierProvider<ElasTechBleDiagnosticController>.value(
            value: controller,
          ),
          ChangeNotifierProvider<SensorRecorderProvider>(
            create: (_) => SensorRecorderProvider(elastechBleInput: controller),
          ),
        ],
        child: const MaterialApp(home: ElasTechBleDiagnosticPage()),
      );

  testWidgets('uses the fixed Smart-H name instead of a scan-result list',
      (tester) async {
    final controller = ElasTechBleDiagnosticController();
    await tester.pumpWidget(app(controller));

    expect(find.text('Connect ElasTech'), findsOneWidget);
    expect(find.textContaining('Smart-H'), findsNothing);
    expect(
      find.textContaining(
          'Connects automatically to your ElasTech respiration belt'),
      findsOneWidget,
    );
    expect(find.byType(TextField), findsNothing);
    expect(find.text('Scan for 15 seconds'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('shows raw notification evidence without claiming device time',
      (tester) async {
    final controller = ElasTechBleDiagnosticController();
    await tester.pumpWidget(app(controller));
    controller.acceptEvent({
      'event': 'connecting',
      'connection_segment': 1,
      'device': '00:00:00:00:00:01',
    });
    controller.acceptEvent({
      'event': 'notification_ready',
      'connection_segment': 1,
      'ok': true,
    });
    controller.acceptEvent({
      'event': 'notification',
      'connection_segment': 1,
      'notification_index': 1,
      'host_monotonic_ns': 123456,
      'host_unix_ns': 987654,
      'raw_hex': 'fa01020aaa',
    });
    await tester.pump();

    expect(find.text('Notifications: 1'), findsOneWidget);
    expect(find.text('Decoded frames: 1'), findsOneWidget);
    expect(find.text('stretch=258 · rate=10'), findsOneWidget);
    expect(find.text('Host monotonic ns: 123456'), findsOneWidget);
    expect(find.textContaining('no device sample timestamp'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });
}
