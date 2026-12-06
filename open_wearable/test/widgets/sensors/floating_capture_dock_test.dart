import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_wearable/models/app_locale_settings.dart';
import 'package:open_wearable/models/labels/label.dart';
import 'package:open_wearable/models/labels/label_group.dart';
import 'package:open_wearable/models/labels/label_group_manager.dart';
import 'package:open_wearable/models/labels/label_group_storage.dart';
import 'package:open_wearable/models/polar_sdk_controller.dart';
import 'package:open_wearable/models/research_participant.dart';
import 'package:open_wearable/theme/app_theme.dart';
import 'package:open_wearable/view_models/capture_timer_controller.dart';
import 'package:open_wearable/view_models/label_group_provider.dart';
import 'package:open_wearable/view_models/label_provider.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/labels/label_group_editor_page.dart';
import 'package:open_wearable/widgets/sensors/values/floating_capture_dock.dart';
import 'package:provider/provider.dart';

class _InMemoryLabelStorage implements LabelGroupStorage {
  _InMemoryLabelStorage(this._groups);
  List<LabelGroup> _groups;

  @override
  Future<List<LabelGroup>> loadLabelGroups() async => List.of(_groups);

  @override
  Future<void> saveLabelGroups(List<LabelGroup> groups) async {
    _groups = List.of(groups);
  }
}

class _ControllableRecorder extends ChangeNotifier
    implements SensorRecorderProvider {
  _ControllableRecorder({
    PolarSdkController? polarSdk,
    ResearchParticipant? participant,
  })  : _polarSdk = polarSdk ?? PolarSdkController(),
        _participant = participant;

  final PolarSdkController _polarSdk;
  final ResearchParticipant? _participant;
  bool _recording = false;
  DateTime? _start;
  Duration? _elapsed;

  @override
  PolarSdkController get polarSdk => _polarSdk;

  @override
  ResearchParticipant? get researchParticipant => _participant;

  @override
  bool get isRecording => _recording;

  @override
  DateTime? get recordingStart => _start;

  @override
  Duration? get sessionElapsed => _elapsed;

  void startSession(DateTime start, Duration elapsed) {
    _recording = true;
    _start = start;
    _elapsed = elapsed;
    notifyListeners();
  }

  void setElapsed(Duration elapsed) {
    _elapsed = elapsed;
  }

  void stopSession() {
    _recording = false;
    _start = null;
    _elapsed = null;
    notifyListeners();
  }

  @override
  Future<void> recordSessionMark(String markId) async {}

  @override
  void dispose() {
    _polarSdk.dispose();
    super.dispose();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets(
      'floating capture dock pops up on recording start, integrates live labels, collapses cleanly, and persists state',
      (tester) async {
    final protocolGroup = LabelGroup(
      name: '中山三院 · 运动激发流程',
      labels: const [
        Label(name: '基线静息', color: Colors.blue),
        Label(name: '目标心率', color: Colors.orange),
        Label(name: '运动后恢复', color: Colors.green),
        Label(name: '咳嗽喘息', color: Colors.red),
      ],
    );
    final labelGroupProvider = LabelGroupProvider(
      manager: LabelGroupManager(
        storage: _InMemoryLabelStorage([protocolGroup]),
      ),
    );
    final labelProvider = LabelProvider(protocolGroup);
    final recorder = _ControllableRecorder();
    final timerController = CaptureTimerController()..bindRecorder(recorder);

    addTearDown(() {
      timerController.dispose();
      recorder.dispose();
      labelProvider.dispose();
      labelGroupProvider.dispose();
    });

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<SensorRecorderProvider>.value(value: recorder),
          ChangeNotifierProvider<CaptureTimerController>.value(
            value: timerController,
          ),
          ChangeNotifierProvider<LabelGroupProvider>.value(
            value: labelGroupProvider,
          ),
          ChangeNotifierProvider<LabelProvider>.value(value: labelProvider),
        ],
        child: MaterialApp(
          locale: AppLocaleSettings.chinese,
          supportedLocales: AppLocaleSettings.supportedLocales,
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: Scaffold(
            body: Stack(
              children: const [
                Center(child: Text('Underlying live chart')),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: FloatingCaptureDock(),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    labelGroupProvider.selectLabelGroup(protocolGroup);
    await tester.pump();

    // Hidden before recording starts.
    expect(find.byKey(const Key('floating-capture-dock-expanded')), findsNothing);
    expect(find.byKey(const Key('floating-capture-dock-collapsed')), findsNothing);

    // Start recording -> floating dock automatically pops up expanded.
    recorder.startSession(DateTime(2026, 12, 5, 10), const Duration(minutes: 2));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('floating-capture-dock-expanded')),
      findsOneWidget,
    );
    expect(find.text('采集计时'), findsOneWidget);
    expect(find.text('Polar H10 未连接'), findsOneWidget);
    expect(find.text('实时分段标签'), findsOneWidget);
    expect(find.text('写入 CSV'), findsOneWidget);
    expect(find.text('基线静息'), findsOneWidget);
    expect(find.text('咳嗽喘息'), findsOneWidget);

    // Verify Android >=48dp touch targets on collapse & start buttons.
    expect(
      tester.getSize(find.byKey(const Key('floating-capture-dock-collapse'))).height,
      greaterThanOrEqualTo(48),
    );
    expect(
      tester.getSize(find.byKey(const Key('start-target-hr-segment'))).height,
      greaterThanOrEqualTo(48),
    );

    // Tap a live label and start Target HR sub-timer.
    await tester.tap(find.text('咳嗽喘息'));
    await tester.pump();
    expect(labelProvider.activeLabel?.name, '咳嗽喘息');

    await tester.tap(find.byKey(const Key('start-target-hr-segment')));
    await tester.pump();
    expect(timerController.activeSegment?.kind, CaptureTimerSegmentKind.targetHeartRate);

    // Collapse to compact floating bar -> total time + active sub-timer remain visible.
    await tester.tap(find.byKey(const Key('floating-capture-dock-collapse')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('floating-capture-dock-collapsed')),
      findsOneWidget,
    );
    expect(find.text('00:02:00'), findsOneWidget);
    expect(find.textContaining('目标心率'), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const Key('floating-capture-dock-expand'))).height,
      greaterThanOrEqualTo(48),
    );

    // Advance time and expand again -> sub-timer and active label persisted.
    recorder.setElapsed(const Duration(minutes: 6));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const Key('floating-capture-dock-expand')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('floating-capture-dock-expanded')),
      findsOneWidget,
    );
    expect(find.text('处于 4–6 分钟目标区间 · 剩余 00:02:00'), findsOneWidget);
    expect(labelProvider.activeLabel?.name, '咳嗽喘息');

    // Stop recording -> dock disappears cleanly.
    recorder.stopSession();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('floating-capture-dock-expanded')), findsNothing);
    expect(find.byKey(const Key('floating-capture-dock-collapsed')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'floating capture cockpit displays live Polar H10 5-zone dial and compact HR pill',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(412, 915);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final polar = PolarSdkController();
    polar.acceptEvent({'event': 'connected', 'device': '20630135'});
    polar.acceptEvent({
      'event': 'hr',
      'samples': [
        {
          'bpm': 152,
          'contact_supported': true,
          'contact': true,
          'rr_ms': [395],
        },
      ],
    });
    // Age 30 => HRmax = 190 bpm; 152 / 190 = 80.0% => Z4.
    final recorder = _ControllableRecorder(
      polarSdk: polar,
      participant: ResearchParticipant(id: 'P001', ageYears: 30),
    )..startSession(DateTime(2026, 12, 5, 10), const Duration(minutes: 1));
    final timerController = CaptureTimerController()..bindRecorder(recorder);
    final labelProvider = LabelProvider(null);

    addTearDown(() {
      timerController.dispose();
      recorder.dispose();
      labelProvider.dispose();
    });

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<SensorRecorderProvider>.value(value: recorder),
          ChangeNotifierProvider<CaptureTimerController>.value(
            value: timerController,
          ),
          ChangeNotifierProvider<LabelProvider>.value(value: labelProvider),
        ],
        child: MaterialApp(
          locale: AppLocaleSettings.chinese,
          supportedLocales: AppLocaleSettings.supportedLocales,
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: AppTheme.lightTheme(),
          home: const MediaQuery(
            data: MediaQueryData(disableAnimations: true),
            child: Scaffold(
              body: Stack(
                children: [
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: FloatingCaptureDock(),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('cockpit-heart-rate-dial')), findsOneWidget);
    expect(find.text('152'), findsOneWidget);
    expect(find.text('最大心率的 80.0%'), findsOneWidget);
    expect(find.text('Z4'), findsOneWidget);
    expect(find.text('Polar H10 未连接'), findsNothing);

    // Collapse to compact pill -> live HR badge stays visible and updates reactively.
    await tester.tap(find.byKey(const Key('floating-capture-dock-collapse')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('floating-capture-pill-hr')), findsOneWidget);
    expect(find.text('152'), findsOneWidget);
    expect(find.text('Z4'), findsOneWidget);

    // Push a Z5 reading (175 / 190 = 92.1% => Z5).
    polar.acceptEvent({
      'event': 'hr',
      'samples': [
        {
          'bpm': 175,
          'contact_supported': true,
          'contact': true,
          'rr_ms': [342],
        },
      ],
    });
    await tester.pump();
    expect(find.text('175'), findsOneWidget);
    expect(find.text('Z5'), findsOneWidget);

    recorder.stopSession();
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  for (final config in [
    (name: '375px light large-text', size: const Size(375, 667), dark: false),
    (name: '375px dark large-text', size: const Size(375, 667), dark: true),
    (name: '412px light side-by-side', size: const Size(412, 915), dark: false),
    (name: 'landscape phone', size: const Size(760, 375), dark: false),
  ]) {
    testWidgets('floating capture dock fits cleanly in ${config.name}',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = config.size;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      final group = LabelGroup(
        name: '中山三院 · 运动激发流程',
        labels: const [
          Label(name: '基线静息', color: Colors.blue),
          Label(name: '热身运动', color: Colors.amber),
          Label(name: '目标心率', color: Colors.orange),
          Label(name: '运动后恢复', color: Colors.green),
          Label(name: '肺功能检测', color: Colors.cyan),
          Label(name: '咳嗽喘息', color: Colors.red),
        ],
      );
      final labelGroupProvider = LabelGroupProvider(
        manager: LabelGroupManager(storage: _InMemoryLabelStorage([group])),
      );
      final labelProvider = LabelProvider(group);
      final polar = PolarSdkController();
      polar.acceptEvent({'event': 'connected', 'device': '20630135'});
      polar.acceptEvent({
        'event': 'hr',
        'samples': [
          {
            'bpm': 152,
            'contact_supported': true,
            'contact': true,
            'rr_ms': [395],
          },
        ],
      });
      final recorder = _ControllableRecorder(
        polarSdk: polar,
        participant: ResearchParticipant(id: 'P001', ageYears: 30),
      )..startSession(DateTime(2026, 12, 5, 10), const Duration(minutes: 3));
      final timerController = CaptureTimerController()..bindRecorder(recorder);
      timerController.startSegment(CaptureTimerSegmentKind.targetHeartRate);

      addTearDown(() {
        timerController.dispose();
        recorder.dispose();
        labelProvider.dispose();
        labelGroupProvider.dispose();
      });

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<SensorRecorderProvider>.value(value: recorder),
            ChangeNotifierProvider<CaptureTimerController>.value(
              value: timerController,
            ),
            ChangeNotifierProvider<LabelGroupProvider>.value(
              value: labelGroupProvider,
            ),
            ChangeNotifierProvider<LabelProvider>.value(value: labelProvider),
          ],
          child: MaterialApp(
            locale: AppLocaleSettings.chinese,
            supportedLocales: AppLocaleSettings.supportedLocales,
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            theme: config.dark ? AppTheme.darkTheme() : AppTheme.lightTheme(),
            home: MediaQuery(
              data: const MediaQueryData(
                disableAnimations: true,
                textScaler: TextScaler.linear(1.3),
              ),
              child: const Scaffold(
                body: Stack(
                  children: [
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: FloatingCaptureDock(),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      labelGroupProvider.selectLabelGroup(group);
      await tester.pump();
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const Key('floating-capture-dock-collapse')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      recorder.stopSession();
      await tester.pump();
    });
  }

  testWidgets('LabelGroupEditorPage renders in Simplified Chinese',
      (tester) async {
    final provider = LabelGroupProvider(
      manager: LabelGroupManager(storage: _InMemoryLabelStorage(const [])),
    );
    addTearDown(provider.dispose);

    await tester.pumpWidget(
      ChangeNotifierProvider<LabelGroupProvider>.value(
        value: provider,
        child: MaterialApp(
          locale: AppLocaleSettings.chinese,
          supportedLocales: AppLocaleSettings.supportedLocales,
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: const LabelGroupEditorPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('新建标签组'), findsOneWidget);
    expect(find.text('标签组名称'), findsOneWidget);
    expect(find.text('标签列表'), findsOneWidget);
    expect(find.text('添加'), findsOneWidget);
    expect(find.text('暂无标签，请点按“添加”。'), findsOneWidget);

    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();
    expect(find.text('添加标签'), findsOneWidget);
    expect(find.text('标签名称'), findsOneWidget);
    expect(find.text('取消'), findsOneWidget);
    expect(find.text('保存'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
