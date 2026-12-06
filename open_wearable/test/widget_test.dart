import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_wearable/view_models/label_group_provider.dart';
import 'package:open_wearable/view_models/label_provider.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider.dart';
import 'package:open_wearable/view_models/wearables_provider.dart';
import 'package:open_wearable/widgets/home_page.dart';
import 'package:provider/provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory storageRoot;

  setUp(() async {
    storageRoot = await Directory.systemTemp.createTemp('home_shell_test_');
    messenger.setMockMethodCallHandler(pathChannel, (call) async {
      // The Data tab lists recording folders on init.
      return storageRoot.path;
    });
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(pathChannel, null);
    await storageRoot.delete(recursive: true);
  });

  Widget buildShell({int initialSectionIndex = 0}) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => WearablesProvider()),
        ChangeNotifierProvider(create: (_) => SensorRecorderProvider()),
        ChangeNotifierProvider(create: (_) => LabelProvider(null)),
        ChangeNotifierProvider(create: (_) => LabelGroupProvider()),
      ],
      child: MaterialApp(
        home: HomePage(initialSectionIndex: initialSectionIndex),
      ),
    );
  }

  IndexedStack shellStack(WidgetTester tester) => tester
      .widget<IndexedStack>(find.byType(IndexedStack).first);

  testWidgets('Home shell shows capsule tabs; dock slot empty while idle', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(buildShell());
    await tester.pump();

    expect(find.byKey(const Key('capture-shell-tab-capture')), findsOneWidget);
    expect(find.byKey(const Key('capture-shell-tab-livedata')), findsOneWidget);
    expect(find.byKey(const Key('capture-shell-tab-data')), findsOneWidget);
    expect(find.byKey(const Key('capture-shell-tab-settings')), findsOneWidget);
    expect(
      find.byKey(const Key('capture-shell-recording-return')),
      findsNothing,
    );
    expect(shellStack(tester).index, 0);
  });

  testWidgets('Legacy settings index three lands on the Settings section', (
    tester,
  ) async {
    await tester.pumpWidget(buildShell(initialSectionIndex: 3));
    await tester.pump();

    expect(shellStack(tester).index, 3);
    expect(find.text('General settings'), findsOneWidget);
  });
}
