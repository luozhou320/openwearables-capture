import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_wearable/models/app_locale_settings.dart';
import 'package:open_wearable/models/polar_sdk_controller.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:open_wearable/widgets/settings/settings_page.dart';
import 'package:open_wearable/widgets/sensors/values/capture_session_timer.dart';
import 'package:open_wearable/widgets/sensors/values/live_data_graph_settings.dart';
import 'package:open_wearable/widgets/sensors/values/polar_h10_live_chart.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _PreviewPolar extends PolarSdkController {
  @override
  Future<void> setWaveformPreview(bool active) async {}
}

class _TestRecorder extends SensorRecorderProvider {
  _TestRecorder(this.polar);

  final PolarSdkController polar;

  @override
  PolarSdkController get polarSdk => polar;
}

Widget _localizedApp(Widget home) {
  return ValueListenableBuilder<Locale>(
    valueListenable: AppLocaleSettings.localeListenable,
    builder: (context, locale, _) => MaterialApp(
      locale: locale,
      supportedLocales: AppLocaleSettings.supportedLocales,
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: home,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await AppLocaleSettings.initialize();
  });

  tearDown(() async {
    await AppLocaleSettings.setLocale(AppLocaleSettings.english);
  });

  test('language defaults to English and restores the saved preference',
      () async {
    expect(AppLocaleSettings.currentLocale, AppLocaleSettings.english);

    await AppLocaleSettings.setLocale(AppLocaleSettings.chinese);
    expect(AppLocaleSettings.currentLocale, AppLocaleSettings.chinese);
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getString('app_display_language_code'), 'zh');

    await AppLocaleSettings.initialize();
    expect(AppLocaleSettings.currentLocale, AppLocaleSettings.chinese);

    await AppLocaleSettings.setLocale(const Locale('fr'));
    expect(AppLocaleSettings.currentLocale, AppLocaleSettings.english);
  });

  testWidgets('Settings changes language immediately and offers both choices',
      (tester) async {
    final recorder = SensorRecorderProvider();
    addTearDown(recorder.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<SensorRecorderProvider>.value(
        value: recorder,
        child: _localizedApp(
          SettingsPage(
            onLogsRequested: () {},
            onConnectRequested: () {},
            onGeneralSettingsRequested: () {},
            onConnectorsRequested: () {},
          ),
        ),
      ),
    );

    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Language'), findsOneWidget);
    expect(find.byKey(const Key('app-language-dropdown')), findsOneWidget);

    await tester.tap(find.byKey(const Key('app-language-dropdown')));
    await tester.pumpAndSettle();
    expect(find.text('English'), findsWidgets);
    expect(find.text('简体中文'), findsOneWidget);
    await tester.tap(find.text('简体中文'));
    await tester.pumpAndSettle();

    expect(AppLocaleSettings.currentLocale, AppLocaleSettings.chinese);
    expect(find.text('设置'), findsOneWidget);
    expect(find.text('语言'), findsOneWidget);
    expect(find.text('通用设置'), findsOneWidget);
    expect(find.text('Settings'), findsNothing);
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getString('app_display_language_code'), 'zh');

    await tester.tap(find.byKey(const Key('app-language-dropdown')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('English').last);
    await tester.pumpAndSettle();
    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Language'), findsOneWidget);
  });

  testWidgets('Chinese Polar summary uses simulated heart-rate samples',
      (tester) async {
    await AppLocaleSettings.setLocale(AppLocaleSettings.chinese);
    final polar = _PreviewPolar()
      ..acceptEvent({
        'event': 'connected',
        'device': 'SIMULATED-H10',
        'connection_segment': 1,
      });
    final recorder = _TestRecorder(polar);
    addTearDown(recorder.dispose);
    addTearDown(polar.dispose);

    await tester.pumpWidget(
      _localizedApp(
        Scaffold(
          body: SingleChildScrollView(
            child: PolarH10LiveChart(
              polar: polar,
              settings: LiveDataGraphSettings.enabled,
              recorder: recorder,
              recording: false,
            ),
          ),
        ),
      ),
    );
    polar.acceptEvent({
      'event': 'hr',
      'samples': [
        {
          'bpm': 72,
          'rr_ms': [822]
        },
        {
          'bpm': 73,
          'rr_ms': [817]
        },
      ],
    });
    await tester.pump();

    expect(find.text('Polar H10 · 心率'), findsOneWidget);
    expect(find.text('60 秒平均'), findsOneWidget);
    expect(find.text('60 秒峰值'), findsOneWidget);
    expect(find.text('信号'), findsOneWidget);
    expect(find.text('接收中'), findsOneWidget);
    expect(find.bySemanticsLabel('当前心率，每分钟 73 次'), findsOneWidget);
    expect(find.bySemanticsLabel('Polar H10状态：接收中'), findsOneWidget);
    expect(find.text('73'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Chinese target and recovery milestones use a simulated clock',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 760);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await AppLocaleSettings.setLocale(AppLocaleSettings.chinese);
    final start = DateTime(2026, 12, 4, 12);
    var elapsed = Duration.zero;

    await tester.pumpWidget(
      _localizedApp(
        MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
          child: Scaffold(
            body: SingleChildScrollView(
              child: CaptureSessionTimer(
                recording: true,
                recordingStart: start,
                sessionElapsed: () => elapsed,
                clock: () => start.add(elapsed),
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.text('采集计时'), findsOneWidget);
    expect(find.text('总录制时间'), findsOneWidget);
    await tester.tap(find.byKey(const Key('start-target-hr-segment')));
    elapsed = const Duration(minutes: 4);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('处于 4–6 分钟目标区间 · 剩余 00:02:00'), findsOneWidget);
    expect(
      tester
          .widget<Semantics>(find.byKey(const Key('segment-milestone-4')))
          .properties
          .label,
      '第 4 分钟检查点：已到',
    );

    elapsed = const Duration(minutes: 6);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('已完成 4–6 分钟目标区间'), findsOneWidget);
    await tester.tap(find.byKey(const Key('end-segment')));
    await tester.pump();
    expect(find.text('已完成分段（1）'), findsOneWidget);

    await tester.tap(find.byKey(const Key('start-recovery-segment')));
    elapsed = const Duration(minutes: 11);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('下次检查：第 10 分钟，倒计时 00:05:00'), findsOneWidget);
    expect(
      tester
          .widget<Semantics>(find.byKey(const Key('segment-milestone-5')))
          .properties
          .label,
      '第 5 分钟检查点：已到',
    );

    elapsed = const Duration(minutes: 21);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('已到第 5、10、15 分钟检查点'), findsOneWidget);
    expect(find.text('仅用于计时提示，不会改动录制数据。'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
