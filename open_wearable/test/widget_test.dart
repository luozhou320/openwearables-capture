import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_earable_flutter/open_earable_flutter.dart';
import 'package:open_wearable/view_models/label_provider.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider.dart';
import 'package:open_wearable/view_models/wearables_provider.dart';
import 'package:open_wearable/widgets/home_page.dart';
import 'package:provider/provider.dart';

void main() {
  testWidgets('Home shell shows top-level navigation', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => WearablesProvider()),
          ChangeNotifierProvider(create: (_) => SensorRecorderProvider()),
          ChangeNotifierProvider(create: (_) => LabelProvider(null)),
          ChangeNotifierProvider(
            create: (_) => FirmwareUpdateRequestProvider(),
          ),
        ],
        child: const MaterialApp(
          home: HomePage(),
        ),
      ),
    );

    expect(find.text('Overview'), findsWidgets);
    expect(find.text('Devices'), findsWidgets);
    expect(find.text('Sensors'), findsWidgets);
    expect(find.text('Apps'), findsNothing);
    expect(find.text('Settings'), findsWidgets);
  });

  testWidgets('Settings uses index three after Apps is hidden', (tester) async {
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => WearablesProvider()),
          ChangeNotifierProvider(create: (_) => SensorRecorderProvider()),
          ChangeNotifierProvider(create: (_) => LabelProvider(null)),
          ChangeNotifierProvider(
            create: (_) => FirmwareUpdateRequestProvider(),
          ),
        ],
        child: const MaterialApp(
          home: HomePage(initialSectionIndex: 3),
        ),
      ),
    );

    expect(find.text('Settings'), findsWidgets);
    expect(find.text('General settings'), findsOneWidget);
    expect(find.text('Apps'), findsNothing);
  });
}
