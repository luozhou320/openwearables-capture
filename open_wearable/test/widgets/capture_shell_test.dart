import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_wearable/models/app_locale_settings.dart';
import 'package:open_wearable/theme/app_theme.dart';
import 'package:open_wearable/view_models/capture_timer_controller.dart';
import 'package:open_wearable/view_models/label_group_provider.dart';
import 'package:open_wearable/view_models/label_provider.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:open_wearable/view_models/wearables_provider.dart';
import 'package:open_wearable/widgets/capture_shell/capture_shell_page.dart';
import 'package:provider/provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory storageRoot;

  setUp(() async {
    storageRoot = await Directory.systemTemp.createTemp('capture_shell_test_');
    messenger.setMockMethodCallHandler(pathChannel, (call) async {
      // RecordingsPage lists folders on init; give it a real empty sandbox.
      return storageRoot.path;
    });
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(pathChannel, null);
    await storageRoot.delete(recursive: true);
  });

  Future<SensorRecorderProvider> pumpShell(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 1400);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final recorder = SensorRecorderProvider();
    final wearables = WearablesProvider();
    final timer = CaptureTimerController()..bindRecorder(recorder);
    addTearDown(() async {
      timer.dispose();
      recorder.dispose();
      wearables.dispose();
    });
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<SensorRecorderProvider>.value(value: recorder),
          ChangeNotifierProvider<WearablesProvider>.value(value: wearables),
          ChangeNotifierProvider<CaptureTimerController>.value(value: timer),
          ChangeNotifierProvider(create: (_) => LabelProvider(null)),
          ChangeNotifierProvider(create: (_) => LabelGroupProvider()),
        ],
        child: MaterialApp(
          locale: AppLocaleSettings.chinese,
          supportedLocales: AppLocaleSettings.supportedLocales,
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: AppTheme.instrumentTheme(),
          home: const CaptureShellPage(),
        ),
      ),
    );
    await tester.pump();
    return recorder;
  }

  IndexedStack shellStack(WidgetTester tester) => tester
      .widget<IndexedStack>(find.byType(IndexedStack).first);

  testWidgets('shell shows capsule tabs and switches sections',
      (tester) async {
    await pumpShell(tester);
    expect(find.byKey(const Key('capture-shell-tab-capture')), findsOneWidget);
    expect(find.byKey(const Key('capture-shell-tab-data')), findsOneWidget);
    expect(find.byKey(const Key('capture-shell-tab-settings')), findsOneWidget);
    expect(find.byKey(const Key('capture-shell-connect')), findsOneWidget);
    expect(shellStack(tester).index, 0);

    await tester.tap(find.byKey(const Key('capture-shell-tab-data')));
    await tester.pump();
    expect(shellStack(tester).index, 1);

    await tester.tap(find.byKey(const Key('capture-shell-tab-settings')));
    await tester.pump();
    expect(shellStack(tester).index, 2);
  });

  testWidgets('connect action opens the device management sheet',
      (tester) async {
    await pumpShell(tester);
    await tester.tap(find.byKey(const Key('capture-shell-connect')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('管理设备'), findsOneWidget);
    Finder inSheet(String text) => find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text(text),
        );
    expect(inSheet('OpenEarable'), findsOneWidget);
    expect(inSheet('Polar H10'), findsOneWidget);
    expect(inSheet('传感器配置与实时数据'), findsOneWidget);
  });

  testWidgets('selecting the Data tab refreshes recordings created later',
      (tester) async {
    await pumpShell(tester);
    // Open Data once: the sandbox is still empty at this point.
    await tester.tap(find.byKey(const Key('capture-shell-tab-data')));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(find.text('暂无录制文件'), findsOneWidget);

    // A recording finishes while the user is back on another tab.
    await tester.tap(find.byKey(const Key('capture-shell-tab-capture')));
    await tester.pump();
    Directory('${storageRoot.path}/Recordings/OpenWearables_Recording_demo')
        .createSync(recursive: true);

    await tester.tap(find.byKey(const Key('capture-shell-tab-data')));
    await tester.pump();
    await tester.pump();
    await tester.pump();

    expect(find.text('OpenWearables_Recording_demo'), findsOneWidget);
    expect(find.text('暂无录制文件'), findsNothing);
  });

  testWidgets('a real device appearing turns demo replay back off',
      (tester) async {
    final recorder = await pumpShell(tester);

    // Demo replay on with no hardware around.
    await tester.tap(find.text('演示回放'));
    await tester.pump();
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);

    // A real Polar H10 connects: demo must switch itself off, with a note.
    recorder.polarSdk.acceptEvent({
      'event': 'connected',
      'device': 'TEST-H10',
      'connection_segment': 1,
    });
    await tester.pump();
    await tester.pump();
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    expect(find.text('已连接真实设备，演示回放已自动关闭'), findsOneWidget);
    // The real input still keeps the wall ready to start.
    expect(find.text('所有输入已就绪'), findsOneWidget);

    // Flush the snackbar timer.
    await tester.pump(const Duration(seconds: 5));

    // Re-enabling the demo afterwards is an explicit user choice and sticks.
    await tester.tap(find.text('演示回放'));
    await tester.pump();
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
  });

  testWidgets('capture home gates the start action until inputs are ready',
      (tester) async {
    final recorder = await pumpShell(tester);
    expect(find.text('选择受试者'), findsOneWidget);
    expect(find.text('Polar H10'), findsOneWidget);
    expect(find.text('请连接设备或开启演示回放'), findsOneWidget);

    // Without any input the start button must not open the session screen.
    await tester.tap(find.byIcon(Icons.play_arrow_rounded));
    await tester.pump();
    expect(find.byKey(const Key('recording-session-screen')), findsNothing);

    // Demo replay is an explicit input and unlocks the flow.
    await tester.tap(find.text('演示回放'));
    await tester.pump();
    expect(find.text('所有输入已就绪'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.play_arrow_rounded));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('recording-session-screen')), findsOneWidget);
    expect(recorder.isPrepared || recorder.isPreparing, isTrue);

    // Cancelling the preparation returns to the wall without committing.
    await tester.tap(find.byKey(const Key('session-cancel-preparation')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('recording-session-screen')), findsNothing);
    expect(recorder.isRecording, isFalse);
    expect(recorder.isPrepared, isFalse);
  });
}
