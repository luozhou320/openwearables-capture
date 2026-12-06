import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_earable_flutter/open_earable_flutter.dart';
import 'package:open_wearable/models/app_locale_settings.dart';
import 'package:open_wearable/models/audio_input_source.dart';
import 'package:open_wearable/models/capture_device_readiness.dart';
import 'package:open_wearable/models/elastech_ble_diagnostic.dart';
import 'package:open_wearable/models/research_participant_registry.dart';
import 'package:open_wearable/theme/app_theme.dart';
import 'package:open_wearable/view_models/audio_input_controller.dart';
import 'package:open_wearable/view_models/capture_timer_controller.dart';
import 'package:open_wearable/view_models/label_group_provider.dart';
import 'package:open_wearable/view_models/label_provider.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:open_wearable/view_models/wearables_provider.dart';
import 'package:open_wearable/widgets/capture_shell/capture_shell_page.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/local_recorder_models.dart';
import 'package:open_wearable/widgets/sensors/values/sensor_values_page.dart';
import 'package:provider/provider.dart';

class _FakeAudioInputPlatform implements AudioInputPlatform {
  List<AudioInputSource> sources = const [
    AudioInputSource.systemDefault,
    djiSource,
  ];

  static const djiSource = AudioInputSource(
    id: 'usb-dji-mic',
    label: 'USB-Audio - Wireless Mic Rx',
    kind: AudioInputSourceKind.external,
  );

  @override
  Future<List<AudioInputSource>> listAudioInputSources() async => sources;

  @override
  Future<bool> startMonitoring(
    AudioInputSource source,
    void Function(double) onLevel,
  ) async =>
      true;

  @override
  Future<void> stopMonitoring() async {}

  @override
  Future<bool> startRecording(
    AudioInputSource source,
    String recordingFolderPath,
    void Function(double) onLevel,
  ) async =>
      true;

  @override
  Future<List<LocalRecorderDraftFile>> stopRecording() async => const [];

  @override
  Future<void> dispose() async {}
}

class _FakeEarable implements Wearable {
  _FakeEarable(this.deviceId);

  @override
  final String deviceId;

  @override
  String get name => 'OpenEarable-TEST';

  @override
  Stream<List<Type>> get capabilityRegistered => const Stream.empty();

  @override
  bool hasCapability<T>() => false;

  @override
  void addDisconnectListener(VoidCallback listener) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Recorder whose participant registry can be seeded directly, so the gate
/// test can flip "participant selected + visit active" without the dialog.
class _GatedRecorder extends SensorRecorderProvider {
  _GatedRecorder({
    required ElasTechBleDiagnosticController belt,
    required AudioInputPlatform audioInputPlatform,
  })  : _registry = const ResearchParticipantRegistry(),
        super(
          elastechBleInput: belt,
          audioInputPlatform: audioInputPlatform,
        );

  ResearchParticipantRegistry _registry;

  void seedParticipants(ResearchParticipantRegistry registry) {
    _registry = registry;
    notifyListeners();
  }

  @override
  ResearchParticipantRegistry get participants => _registry;

  @override
  bool get isParticipantChangePending => false;
}

/// Recorder with a controllable recording flag for the dock's
/// recording-return button: no hardware, no files, just session state.
class _CockpitRecorder extends SensorRecorderProvider {
  bool _recording = false;

  void setRecording(bool value) {
    _recording = value;
    notifyListeners();
  }

  @override
  bool get isRecording => _recording;

  @override
  DateTime? get recordingStart =>
      _recording ? DateTime.fromMillisecondsSinceEpoch(0) : null;

  @override
  Duration? get sessionElapsed =>
      _recording ? const Duration(seconds: 5) : null;

  @override
  List<CaptureDeviceReadiness> get deviceReadiness => const [];

  @override
  List<CaptureDeviceReadiness> get liveDeviceHealth => const [];

  @override
  Future<void> recordSessionMark(String markId) async {}

  @override
  Future<void> stopRecording(bool turnOffMic) async {
    setRecording(false);
  }
}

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

  Future<SensorRecorderProvider> pumpShell(
    WidgetTester tester, {
    SensorRecorderProvider? recorder,
    WearablesProvider? wearables,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 1400);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    recorder ??= SensorRecorderProvider();
    wearables ??= WearablesProvider();
    final timer = CaptureTimerController()..bindRecorder(recorder);
    addTearDown(() async {
      timer.dispose();
      recorder!.dispose();
      wearables!.dispose();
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

  IndexedStack shellStack(WidgetTester tester) =>
      tester.widget<IndexedStack>(find.byType(IndexedStack).first);

  testWidgets('shell shows capsule tabs and switches sections',
      (tester) async {
    await pumpShell(tester);
    expect(find.byKey(const Key('capture-shell-tab-capture')), findsOneWidget);
    expect(find.byKey(const Key('capture-shell-tab-livedata')), findsOneWidget);
    expect(find.byKey(const Key('capture-shell-tab-data')), findsOneWidget);
    expect(find.byKey(const Key('capture-shell-tab-settings')), findsOneWidget);
    // The dock's trailing slot stays empty while nothing is recording.
    expect(
      find.byKey(const Key('capture-shell-recording-return')),
      findsNothing,
    );
    expect(shellStack(tester).index, 0);

    await tester.tap(find.byKey(const Key('capture-shell-tab-livedata')));
    await tester.pump();
    expect(shellStack(tester).index, 1);
    expect(find.byType(SensorValuesPage), findsOneWidget);

    await tester.tap(find.byKey(const Key('capture-shell-tab-data')));
    await tester.pump();
    expect(shellStack(tester).index, 2);

    await tester.tap(find.byKey(const Key('capture-shell-tab-settings')));
    await tester.pump();
    expect(shellStack(tester).index, 3);
  });

  testWidgets(
      'recording return button appears only while recording and reopens '
      'the cockpit without a new countdown', (tester) async {
    final recorder = _CockpitRecorder();
    await pumpShell(tester, recorder: recorder);
    expect(
      find.byKey(const Key('capture-shell-recording-return')),
      findsNothing,
      reason: 'Idle dock must not show the return button.',
    );

    recorder.setRecording(true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.byKey(const Key('capture-shell-recording-return')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('capture-shell-recording-return')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      find.byKey(const Key('recording-session-screen')),
      findsOneWidget,
    );
    expect(find.text('正在录制'), findsOneWidget);
    expect(
      find.text('准备采集'),
      findsNothing,
      reason: 'Resuming must skip the countdown/preparation flow.',
    );

    // Minimize returns to the shell; the session (and the button) persist.
    await tester.tap(find.byKey(const Key('cockpit-minimize')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('recording-session-screen')), findsNothing);
    expect(recorder.isRecording, isTrue);
    expect(
      find.byKey(const Key('capture-shell-recording-return')),
      findsOneWidget,
    );

    // Stopping hides the button again.
    recorder.setRecording(false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.byKey(const Key('capture-shell-recording-return')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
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
    // One device alone is not enough: the wall lists what is still missing.
    expect(find.text('所有输入已就绪'), findsNothing);
    expect(
      find.text('缺少: OpenEarable ×2 · ElasTech · 呼吸音'),
      findsOneWidget,
    );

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
    expect(
      find.text('缺少: OpenEarable ×2 · ElasTech · Polar H10 · 呼吸音'),
      findsOneWidget,
    );

    // Without the required inputs the start button must not open the flow.
    await tester.tap(find.byIcon(Icons.play_arrow_rounded));
    await tester.pump();
    expect(find.byKey(const Key('recording-session-screen')), findsNothing);

    // Demo replay is the explicit exemption and unlocks the flow.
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

  testWidgets(
      'all devices connected still requires a participant with an active visit',
      (tester) async {
    final belt = ElasTechBleDiagnosticController();
    addTearDown(belt.dispose);
    final recorder = _GatedRecorder(
      belt: belt,
      audioInputPlatform: _FakeAudioInputPlatform(),
    );
    final wearables = WearablesProvider()
      ..addWearable(_FakeEarable('EAR-L'))
      ..addWearable(_FakeEarable('EAR-R'));
    await pumpShell(tester, recorder: recorder, wearables: wearables);

    // Every required device input is live.
    belt.acceptEvent({
      'event': 'connecting',
      'connection_segment': 1,
      'device': 'TEST-BELT',
    });
    belt.acceptEvent({
      'event': 'connection_state',
      'connection_segment': 1,
      'state': 2,
    });
    belt.acceptEvent({
      'event': 'notification_ready',
      'ok': true,
      'connection_segment': 1,
    });
    recorder.polarSdk.acceptEvent({
      'event': 'connected',
      'device': 'TEST-H10',
      'connection_segment': 1,
    });
    await recorder.selectAudioInputSource(_FakeAudioInputPlatform.djiSource);
    await recorder.refreshAudioInputSources();
    await tester.pump();

    // No participant yet: the gate stays closed and says why.
    expect(find.text('选择受试者并开始访视后才能采集'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.play_arrow_rounded));
    await tester.pump();
    expect(find.byKey(const Key('recording-session-screen')), findsNothing);

    // Participant selected but no active visit: still closed.
    const profile = ResearchParticipantProfile(
      id: 'P001',
      name: 'Alice',
      birthYear: 1990,
      birthMonth: 5,
      sex: ParticipantSex.female,
      heightCm: 165,
      weightKg: 55,
    );
    recorder.seedParticipants(
      const ResearchParticipantRegistry(profiles: [profile]).select('P001'),
    );
    await tester.pump();
    expect(find.text('开始或继续访视'), findsOneWidget);

    // Active visit: the gate opens.
    recorder.seedParticipants(
      recorder.participants.startVisit(165, 55, DateTime(2026, 12, 5)),
    );
    await tester.pump();
    expect(find.text('所有输入已就绪'), findsOneWidget);

    // Flush the belt telemetry timer so the test can end cleanly.
    belt.acceptEvent({'event': 'disconnected', 'connection_segment': 1});
    await tester.pump(const Duration(seconds: 1));
  });
}
