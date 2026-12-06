import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_wearable/models/app_locale_settings.dart';
import 'package:open_wearable/models/capture_device_readiness.dart';
import 'package:open_wearable/theme/app_theme.dart';
import 'package:open_wearable/view_models/capture_timer_controller.dart';
import 'package:open_wearable/view_models/event_mark_provider.dart';
import 'package:open_wearable/view_models/label_provider.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/recording_session_screen.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('Start Now cannot bypass preparation and all-green readiness',
      (tester) async {
    final recorder = _FakeRecorder();
    final timer = CaptureTimerController()..bindRecorder(recorder);
    final preparation = Completer<void>();
    var prepareCalls = 0;
    var commitCalls = 0;
    await tester.pumpWidget(
      _wrap(
        recorder: recorder,
        timer: timer,
        onPrepare: () {
          prepareCalls += 1;
          return preparation.future;
        },
        onCommit: () async {
          commitCalls += 1;
          recorder.setRecording(true);
        },
      ),
    );

    await tester.tap(find.text('开始录制'));
    await tester.pump();
    expect(prepareCalls, 1);
    expect(find.text('3'), findsOneWidget);

    await tester.tap(find.byKey(const Key('session-start-now')));
    await tester.pump(const Duration(seconds: 4));
    expect(commitCalls, 0, reason: 'Preparation is still pending.');

    recorder.setDevices(const [
      CaptureDeviceReadiness(
        id: 'polar',
        name: 'Polar H10',
        state: CaptureDeviceReadinessState.ready,
        detail: 'HR, ECG and ACC ready',
      ),
    ]);
    preparation.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(commitCalls, 1);
    expect(find.byKey(const Key('recording-session-screen')), findsOneWidget);
    expect(find.byKey(const Key('fullscreen-stop-recording')), findsOneWidget);
    expect(find.text('Polar H10'), findsOneWidget);
    expect(find.text('正常'), findsOneWidget);

    timer.dispose();
    recorder.dispose();
  });

  testWidgets('cancelling an in-flight preparation closes without commit',
      (tester) async {
    final recorder = _FakeRecorder();
    final timer = CaptureTimerController()..bindRecorder(recorder);
    final preparation = Completer<void>();
    var commitCalls = 0;
    await tester.pumpWidget(
      _wrap(
        recorder: recorder,
        timer: timer,
        onPrepare: () => preparation.future,
        onCommit: () async => commitCalls += 1,
      ),
    );
    await tester.tap(find.text('开始录制'));
    await tester.pump();
    await tester.tap(find.byKey(const Key('session-cancel-preparation')));
    await tester.pump();
    expect(recorder.cancelCalls, 1);
    preparation.completeError(StateError('Recording preparation cancelled.'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(commitCalls, 0);
    expect(find.byKey(const Key('recording-session-screen')), findsNothing);

    timer.dispose();
    recorder.dispose();
  });

  testWidgets('closing preparation errors releases the route', (tester) async {
    final recorder = _FakeRecorder();
    final timer = CaptureTimerController()..bindRecorder(recorder);
    await tester.pumpWidget(
      _wrap(
        recorder: recorder,
        timer: timer,
        onPrepare: () async => throw StateError('Preparation failed'),
        onCommit: () async {},
      ),
    );
    await tester.tap(find.text('开始录制'));
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byKey(const Key('session-close-preparation')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byKey(const Key('recording-session-screen')), findsNothing);
    timer.dispose();
    recorder.dispose();
  });

  testWidgets('an unstarted commit releases prepared inputs before closing',
      (tester) async {
    final recorder = _FakeRecorder()
      ..setDevices(const [
        CaptureDeviceReadiness(
          id: 'polar',
          name: 'Polar H10',
          state: CaptureDeviceReadinessState.ready,
          detail: 'HR, ECG and ACC ready',
        ),
      ]);
    final timer = CaptureTimerController()..bindRecorder(recorder);
    await tester.pumpWidget(
      _wrap(
        recorder: recorder,
        timer: timer,
        onPrepare: () async {},
        onCommit: () async {},
      ),
    );
    await tester.tap(find.text('开始录制'));
    await tester.pump();
    await tester.tap(find.byKey(const Key('session-start-now')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(recorder.cancelCalls, 1);
    expect(find.byKey(const Key('recording-session-screen')), findsNothing);
    timer.dispose();
    recorder.dispose();
  });

  testWidgets('full-screen cockpit supports protocol timer and hold-to-stop',
      (tester) async {
    final recorder = _FakeRecorder()
      ..setDevices(const [
        CaptureDeviceReadiness(
          id: 'polar',
          name: 'Polar H10',
          state: CaptureDeviceReadinessState.ready,
          detail: 'Heart rate and raw streams active',
        ),
        CaptureDeviceReadiness(
          id: 'elastech',
          name: 'ElasTech',
          state: CaptureDeviceReadinessState.ready,
          detail: 'Respiration data active',
        ),
      ]);
    final timer = CaptureTimerController()..bindRecorder(recorder);
    var stopCalls = 0;
    await tester.pumpWidget(
      _wrap(
        recorder: recorder,
        timer: timer,
        onPrepare: () async {},
        onCommit: () async => recorder.setRecording(true),
        onStop: () async {
          stopCalls += 1;
          recorder.setRecording(false);
        },
      ),
    );
    await tester.tap(find.text('开始录制'));
    await tester.pump();
    await tester.tap(find.byKey(const Key('session-start-now')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('正在录制'), findsOneWidget);
    recorder.setDevices(const [
      CaptureDeviceReadiness(
        id: 'polar',
        name: 'Polar H10',
        state: CaptureDeviceReadinessState.ready,
        detail: 'Heart rate and raw streams active',
      ),
      CaptureDeviceReadiness(
        id: 'elastech',
        name: 'ElasTech',
        state: CaptureDeviceReadinessState.warning,
        detail: 'No respiration data for more than 2 seconds',
      ),
    ]);
    await tester.pump();
    expect(find.text('需要注意'), findsOneWidget);
    expect(find.text('检查数据'), findsOneWidget);
    await tester.tap(find.byKey(const Key('fullscreen-target-hr-segment')));
    await tester.pump();
    expect(timer.activeSegment?.kind, CaptureTimerSegmentKind.targetHeartRate);
    expect(find.byKey(const Key('fullscreen-segment-elapsed')), findsOneWidget);

    await tester.tap(find.byKey(const Key('fullscreen-stop-recording')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(stopCalls, 0, reason: 'A short tap must never stop the session.');
    expect(find.byKey(const Key('recording-session-screen')), findsOneWidget);

    // Holding briefly and releasing early must not stop either (regression:
    // animateTo(0) used to finish with status "completed" and fired a stop).
    // Small pump steps keep both forward and reverse animations advancing;
    // one big pump would only anchor the animation start frame.
    final earlyRelease = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('fullscreen-stop-recording'))),
    );
    for (var i = 0; i < 9; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await earlyRelease.up();
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(stopCalls, 0, reason: 'Releasing before 1.5 s must not stop.');
    expect(find.byKey(const Key('recording-session-screen')), findsOneWidget);

    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('fullscreen-stop-recording'))),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(stopCalls, 0, reason: 'Half a second of holding must not stop.');
    for (var i = 0; i < 20 && stopCalls == 0; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(stopCalls, 1);
    expect(find.byKey(const Key('recording-session-screen')), findsNothing);

    timer.dispose();
    recorder.dispose();
  });
  testWidgets('cockpit fits narrow, landscape, large-text and dark layouts',
      (tester) async {
    addTearDown(tester.view.reset);
    final cases = [
      (
        size: const Size(375, 812),
        dark: false,
        scale: 1.3,
        reduceMotion: true,
      ),
      (
        size: const Size(412, 915),
        dark: true,
        scale: 1.0,
        reduceMotion: false,
      ),
      (
        size: const Size(915, 412),
        dark: true,
        scale: 1.3,
        reduceMotion: true,
      ),
    ];
    for (final testCase in cases) {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = testCase.size;
      final recorder = _FakeRecorder()..setDevices(_allReadyDevices);
      final timer = CaptureTimerController()..bindRecorder(recorder);
      await tester.pumpWidget(
        _wrap(
          recorder: recorder,
          timer: timer,
          dark: testCase.dark,
          textScale: testCase.scale,
          reduceMotion: testCase.reduceMotion,
          onPrepare: () async {},
          onCommit: () async => recorder.setRecording(true),
        ),
      );
      await tester.tap(find.text('开始录制'));
      await tester.pump();
      await tester.tap(find.byKey(const Key('session-start-now')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('正在录制'), findsOneWidget);
      expect(
        find.byKey(const Key('fullscreen-stop-recording')),
        findsOneWidget,
      );
      await tester.ensureVisible(
        find.byKey(const Key('fullscreen-target-hr-segment')),
      );
      await tester.pump();
      expect(
        tester.takeException(),
        isNull,
        reason: 'Overflow in ${testCase.size}, scale ${testCase.scale}',
      );
      final stopRect = tester.getRect(
        find.byKey(const Key('fullscreen-stop-recording')),
      );
      expect(stopRect.top, greaterThanOrEqualTo(0));
      expect(stopRect.bottom, lessThanOrEqualTo(testCase.size.height));
      await tester.pumpWidget(const SizedBox());
      timer.dispose();
      recorder.dispose();
    }
  });

  testWidgets('cockpit event marks and manual protocol timers', (tester) async {
    final recorder = _FakeRecorder()..setDevices(_allReadyDevices);
    final timer = CaptureTimerController()..bindRecorder(recorder);
    await tester.pumpWidget(
      _wrap(
        recorder: recorder,
        timer: timer,
        onPrepare: () async {},
        onCommit: () async => recorder.setRecording(true),
      ),
    );
    await tester.tap(find.text('开始录制'));
    await tester.pump();
    await tester.tap(find.byKey(const Key('session-start-now')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('正在录制'), findsOneWidget);

    // Event marks card with the clinical quick marks.
    expect(find.text('关键事件标记'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('event-mark-cough')));
    await tester.tap(find.byKey(const Key('event-mark-cough')));
    await tester.pump();
    expect(timer.lastMarkId, 'cough');
    expect(find.textContaining('最近标记'), findsOneWidget);

    // Both manual timers are offered; recovery shows a timeline with
    // 5/10/15 min tick marks.
    await tester.ensureVisible(
      find.byKey(const Key('fullscreen-recovery-segment')),
    );
    await tester.tap(find.byKey(const Key('fullscreen-recovery-segment')));
    await tester.pump();
    expect(find.byKey(const Key('segment-timeline')), findsOneWidget);
    expect(find.text('5 分'), findsOneWidget);
    expect(find.text('10 分'), findsOneWidget);
    expect(find.text('15 分'), findsOneWidget);
    expect(timer.activeSegment?.kind, CaptureTimerSegmentKind.recovery);

    timer.dispose();
    recorder.dispose();
  });

  testWidgets('event marks can be added, removed and restored from the '
      'manage sheet', (tester) async {
    final recorder = _FakeRecorder()..setDevices(_allReadyDevices);
    final timer = CaptureTimerController()..bindRecorder(recorder);
    await tester.pumpWidget(
      _wrap(
        recorder: recorder,
        timer: timer,
        onPrepare: () async {},
        onCommit: () async => recorder.setRecording(true),
      ),
    );
    await tester.tap(find.text('开始录制'));
    await tester.pump();
    await tester.tap(find.byKey(const Key('session-start-now')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('正在录制'), findsOneWidget);

    // Open the manager sheet from the chip row.
    await tester.ensureVisible(find.byKey(const Key('event-marks-manage')));
    await tester.tap(find.byKey(const Key('event-marks-manage')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.byKey(const Key('event-mark-row-cough')), findsOneWidget);

    // Empty name is rejected with an inline error.
    await tester.tap(find.byKey(const Key('event-mark-add')));
    await tester.pump();
    expect(find.text('名称为空或已存在'), findsOneWidget);

    // Add a custom mark.
    await tester.enterText(
      find.byKey(const Key('event-mark-name-field')),
      '吸入剂',
    );
    await tester.tap(find.byKey(const Key('event-mark-add')));
    await tester.pump();
    expect(find.text('吸入剂'), findsOneWidget);

    // Delete a builtin mark.
    await tester.ensureVisible(find.byKey(const Key('event-mark-delete-cough')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('event-mark-delete-cough')));
    await tester.pump();
    expect(find.byKey(const Key('event-mark-row-cough')), findsNothing);

    // Close the sheet: the cockpit chips reflect both changes.
    Navigator.of(tester.element(find.byType(BottomSheet))).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('event-mark-cough')), findsNothing);
    expect(find.text('吸入剂'), findsOneWidget);

    // Reopen and restore the defaults.
    await tester.ensureVisible(find.byKey(const Key('event-marks-manage')));
    await tester.tap(find.byKey(const Key('event-marks-manage')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const Key('event-marks-restore-defaults')));
    await tester.pump();
    expect(find.byKey(const Key('event-mark-row-cough')), findsOneWidget);

    timer.dispose();
    recorder.dispose();
  });

  testWidgets('manage sheet shrinks instead of overflowing when the '
      'keyboard is up', (tester) async {
    final recorder = _FakeRecorder()..setDevices(_allReadyDevices);
    final timer = CaptureTimerController()..bindRecorder(recorder);
    await tester.pumpWidget(
      _wrap(
        recorder: recorder,
        timer: timer,
        onPrepare: () async {},
        onCommit: () async => recorder.setRecording(true),
      ),
    );
    await tester.tap(find.text('开始录制'));
    await tester.pump();
    await tester.tap(find.byKey(const Key('session-start-now')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    await tester.ensureVisible(find.byKey(const Key('event-marks-manage')));
    await tester.tap(find.byKey(const Key('event-marks-manage')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(BottomSheet), findsOneWidget);

    // Simulate the on-screen keyboard: half the 800x600 test surface.
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await tester.pump();
    expect(
      tester.takeException(),
      isNull,
      reason: 'The mark list must shrink when the keyboard pushes the '
          'sheet up (real device showed a 26px overflow before the fix).',
    );
    expect(find.byKey(const Key('event-mark-add')), findsOneWidget);

    timer.dispose();
    recorder.dispose();
  });

  testWidgets('cockpit minimizes and resumes without touching the session',
      (tester) async {
    final recorder = _FakeRecorder()..setDevices(_allReadyDevices);
    final timer = CaptureTimerController()..bindRecorder(recorder);
    var prepareCalls = 0;
    var commitCalls = 0;
    var stopCalls = 0;
    await tester.pumpWidget(
      _wrap(
        recorder: recorder,
        timer: timer,
        onPrepare: () async => prepareCalls += 1,
        onCommit: () async {
          commitCalls += 1;
          recorder.setRecording(true);
        },
        onStop: () async {
          stopCalls += 1;
          recorder.setRecording(false);
        },
      ),
    );
    await tester.tap(find.text('开始录制'));
    await tester.pump();
    await tester.tap(find.byKey(const Key('session-start-now')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('正在录制'), findsOneWidget);
    expect(prepareCalls, 1);
    expect(commitCalls, 1);

    // Minimize: the route closes, the session keeps recording.
    await tester.tap(find.byKey(const Key('cockpit-minimize')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byKey(const Key('recording-session-screen')), findsNothing);
    expect(recorder.isRecording, isTrue);
    expect(stopCalls, 0);

    // Reopening resumes the live cockpit directly: no countdown, no new
    // preparation or commit.
    await tester.tap(find.text('开始录制'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('正在录制'), findsOneWidget);
    expect(prepareCalls, 1);
    expect(commitCalls, 1);
    expect(find.byKey(const Key('fullscreen-stop-recording')), findsOneWidget);

    // A long hold still stops the resumed session.
    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('fullscreen-stop-recording'))),
    );
    for (var i = 0; i < 20 && stopCalls == 0; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await gesture.up();
    await tester.pump();
    // The resumed route uses a 280 ms genie transition.
    await tester.pump(const Duration(milliseconds: 350));
    expect(stopCalls, 1);
    expect(find.byKey(const Key('recording-session-screen')), findsNothing);

    timer.dispose();
    recorder.dispose();
  });
}

List<CaptureDeviceReadiness> get _allReadyDevices => const [
      CaptureDeviceReadiness(
        id: 'polar',
        name: 'Polar H10',
        state: CaptureDeviceReadinessState.ready,
        detail: 'Heart rate and raw streams active',
      ),
      CaptureDeviceReadiness(
        id: 'elastech',
        name: 'ElasTech',
        state: CaptureDeviceReadinessState.ready,
        detail: 'Respiration data receiving',
      ),
      CaptureDeviceReadiness(
        id: 'left',
        name: 'OpenEarable Left',
        state: CaptureDeviceReadinessState.ready,
        detail: 'SD recording confirmed',
      ),
      CaptureDeviceReadiness(
        id: 'right',
        name: 'OpenEarable Right',
        state: CaptureDeviceReadinessState.ready,
        detail: 'SD recording confirmed',
      ),
      CaptureDeviceReadiness(
        id: 'audio',
        name: 'DJI Mic 2',
        state: CaptureDeviceReadinessState.ready,
        detail: 'Audio recording active',
      ),
    ];

Widget _wrap({
  required _FakeRecorder recorder,
  required CaptureTimerController timer,
  required Future<void> Function() onPrepare,
  required Future<void> Function() onCommit,
  Future<void> Function()? onStop,
  bool dark = false,
  double textScale = 1,
  bool reduceMotion = false,
}) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<SensorRecorderProvider>.value(value: recorder),
      ChangeNotifierProvider<CaptureTimerController>.value(value: timer),
      ChangeNotifierProvider(create: (_) => LabelProvider(null)),
      ChangeNotifierProvider(create: (_) => EventMarkProvider()),
    ],
    child: MaterialApp(
      locale: AppLocaleSettings.chinese,
      supportedLocales: AppLocaleSettings.supportedLocales,
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: dark ? AppTheme.darkTheme() : AppTheme.lightTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
          disableAnimations: reduceMotion,
        ),
        child: child!,
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: FilledButton(
              onPressed: () {
                unawaited(
                  showRecordingSessionScreen(
                    context: context,
                    isDemo: true,
                    participantSummary: 'P001 · Demo',
                    resumeRecording: recorder.isRecording,
                    onPrepareRecording: onPrepare,
                    onCommitRecording: onCommit,
                    onStopRecording: onStop ?? () async {},
                  ),
                );
              },
              child: const Text('开始录制'),
            ),
          ),
        ),
      ),
    ),
  );
}

class _FakeRecorder extends SensorRecorderProvider {
  bool _recording = false;
  List<CaptureDeviceReadiness> _devices = const [];
  int cancelCalls = 0;

  @override
  bool get isRecording => _recording;

  @override
  DateTime? get recordingStart =>
      _recording ? DateTime.fromMillisecondsSinceEpoch(0) : null;

  @override
  Duration? get sessionElapsed =>
      _recording ? const Duration(seconds: 2) : null;

  @override
  List<CaptureDeviceReadiness> get deviceReadiness => _devices;

  @override
  List<CaptureDeviceReadiness> get liveDeviceHealth => _devices;

  @override
  bool get allDevicesReady => _devices.every((device) => device.isReady);

  @override
  Future<void> cancelRecordingPreparation() async {
    cancelCalls += 1;
  }

  void setDevices(List<CaptureDeviceReadiness> devices) {
    _devices = devices;
    notifyListeners();
  }

  void setRecording(bool value) {
    _recording = value;
    notifyListeners();
  }
}
