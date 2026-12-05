import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_earable_flutter/open_earable_flutter.dart';
import 'package:open_wearable/models/app_locale_settings.dart';
import 'package:open_wearable/models/audio_input_source.dart';
import 'package:open_wearable/models/capture_telemetry.dart';
import 'package:open_wearable/models/polar_sdk_controller.dart';
import 'package:open_wearable/view_models/label_group_provider.dart';
import 'package:open_wearable/view_models/sensor_configuration_provider.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:open_wearable/view_models/wearables_provider.dart';
import 'package:open_wearable/widgets/sensors/configuration/edge_recorder_prefix_row.dart';
import 'package:open_wearable/widgets/sensors/configuration/microphone_configuration_card.dart';
import 'package:open_wearable/widgets/sensors/configuration/sensor_configuration_detail_view.dart';
import 'package:open_wearable/widgets/sensors/configuration/sensor_configuration_value_row.dart';
import 'package:open_wearable/widgets/sensors/configuration/sensor_configuration_view.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/labels/label_group_dropdown.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/research_dashboard.dart';
import 'package:provider/provider.dart';

Widget _chineseApp(Widget child) {
  return MaterialApp(
    locale: AppLocaleSettings.chinese,
    supportedLocales: AppLocaleSettings.supportedLocales,
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: Scaffold(body: child),
  );
}

void main() {
  testWidgets(
      'toggling Data Targets updates sampling-rate dropdown cleanly without assertion errors',
      (tester) async {
    final recorder = _FakeConfigRecorder();
    final config = _MultiOptionConfiguration();
    final manager = _FakeConfigManager(config);
    final settings =
        SensorConfigurationProvider(sensorConfigurationManager: manager)
          ..addSensorConfiguration(config, config.streamAndRecord800);
    addTearDown(() async {
      settings.dispose();
      recorder.dispose();
      await manager.reports.close();
    });

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<SensorRecorderProvider>.value(value: recorder),
          ChangeNotifierProvider<SensorConfigurationProvider>.value(
            value: settings,
          ),
        ],
        child: _chineseApp(
          SensorConfigurationDetailView(sensorConfiguration: config),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('数据目标'), findsOneWidget);
    expect(find.text('实时传输到手机'), findsOneWidget);
    expect(find.text('记录到 SD 卡'), findsOneWidget);
    expect(find.text('采样率'), findsOneWidget);
    expect(find.text('800.00 Hz'), findsOneWidget);

    // Toggle "Live stream to phone" OFF, changing the active options set from
    // {stream, record} to {record}. Previously DropdownButtonFormField kept
    // its stale FormFieldState value and threw a DropdownButton assertion.
    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // Sampling-rate dropdown remains interactive and selects a new rate.
    await tester
        .tap(find.byType(DropdownButtonFormField<SensorConfigurationValue>));
    await tester.pumpAndSettle();
    expect(find.text('100.00 Hz'), findsWidgets);
    await tester.tap(find.text('100.00 Hz').last);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final selected =
        settings.getSelectedConfigurationValue(config) as SensorConfigurationOpenEarableV2Value?;
    expect(selected?.frequencyHz, 100.0);
    expect(
      selected?.options,
      equals({const RecordSensorConfigOption()}),
    );
  });

  testWidgets(
      'Configure tab, microphone dropdown, prefix row, and recorder widgets render in Simplified Chinese',
      (tester) async {
    final recorder = _FakeConfigRecorder();
    final wearables = WearablesProvider();
    final config = _MultiOptionConfiguration(name: 'Bone Conduction Accelerometer');
    final manager = _FakeConfigManager(config);
    final settings =
        SensorConfigurationProvider(sensorConfigurationManager: manager)
          ..addSensorConfiguration(config, config.streamAndRecord800);
    final edge = _FakeEdgeManager('sensor_log_');
    final polar = PolarSdkController();
    final telemetry = CaptureTelemetry();
    final labelGroups = LabelGroupProvider();
    addTearDown(() async {
      settings.dispose();
      wearables.dispose();
      recorder.dispose();
      polar.dispose();
      telemetry.dispose();
      labelGroups.dispose();
      await manager.reports.close();
    });

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<SensorRecorderProvider>.value(value: recorder),
          ChangeNotifierProvider<WearablesProvider>.value(value: wearables),
          ChangeNotifierProvider<SensorConfigurationProvider>.value(
            value: settings,
          ),
          ChangeNotifierProvider<LabelGroupProvider>.value(value: labelGroups),
        ],
        child: _chineseApp(
          SingleChildScrollView(
            child: Column(
              children: [
                SensorConfigurationValueRow(sensorConfiguration: config),
                EdgeRecorderPrefixRow(manager: edge),
                const MicrophoneConfigurationCard(),
                SizedBox(
                  height: 360,
                  child: const SensorConfigurationView(),
                ),
                const LabelGroupDropdown(),
                ResearchDashboard(
                  polar: polar,
                  telemetry: telemetry,
                  wearables: const [],
                  recording: false,
                  busy: false,
                  demo: false,
                  onDemoChanged: (_) {},
                  beltEnabled: true,
                  beltStatus: null,
                  usesEarableSdStorage: true,
                  recordPhoneAudio: true,
                  audioInputLabel: 'System Default',
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('骨传导加速度计'), findsOneWidget);
    expect(find.text('设备端文件名前缀'), findsOneWidget);
    expect(find.text('呼吸音麦克风'), findsWidgets);
    expect(find.text('系统默认'), findsWidgets);
    expect(find.text('应用配置'), findsOneWidget);
    expect(find.text('无标签'), findsOneWidget);
    expect(find.text('科研采集'), findsOneWidget);
    expect(find.text('设备输入'), findsOneWidget);
    expect(find.text('演示回放'), findsOneWidget);
    expect(find.text('已启用 · 系统默认（48 kHz WAV）'), findsOneWidget);

    // Open microphone sheet and switch from System Default to Off.
    await tester.tap(
      find
          .descendant(
            of: find.byType(InkWell),
            matching: find.text('呼吸音麦克风'),
          )
          .first,
    );
    await tester.pumpAndSettle();
    expect(find.text('呼吸音麦克风'), findsWidgets);
    expect(find.text('音频源'), findsOneWidget);
    expect(find.text('刷新输入设备'), findsOneWidget);

    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('关闭').last);
    await tester.pumpAndSettle();
    expect(recorder.selectedAudioInputSource, isNull);
    expect(tester.takeException(), isNull);
  });
}

class _FakeConfigRecorder extends ChangeNotifier
    implements SensorRecorderProvider {
  AudioInputSource? _selectedAudio = AudioInputSource.systemDefault;
  final List<AudioInputSource> _sources = const [
    AudioInputSource.systemDefault,
    AudioInputSource(
      id: 'usb:1',
      label: 'USB Tracheal Mic',
      kind: AudioInputSourceKind.external,
    ),
  ];

  @override
  bool get isRecordingLocked => false;

  @override
  bool get usesEarableSdStorage => true;

  @override
  List<AudioInputSource> get audioInputSources => _sources;

  @override
  AudioInputSource? get selectedAudioInputSource => _selectedAudio;

  @override
  bool get isAudioInputSelectionPending => false;

  @override
  Future<void> selectAudioInputSource(AudioInputSource? source) async {
    _selectedAudio = source;
    notifyListeners();
  }

  @override
  void startAudioInputSourceRefresh() {}

  @override
  void stopAudioInputSourceRefresh() {}

  @override
  Future<void> refreshAudioInputSources() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeEdgeManager implements EdgeRecorderManager {
  _FakeEdgeManager(this._prefix);

  String _prefix;

  @override
  Future<String> get filePrefix async => _prefix;

  @override
  Future<void> setFilePrefix(String value) async {
    _prefix = value;
  }
}

class _MultiOptionConfiguration extends ConfigurableSensorConfiguration<
    SensorConfigurationOpenEarableV2Value> {
  _MultiOptionConfiguration({super.name = 'IMU'})
      : super(
          availableOptions: {
            const StreamSensorConfigOption(),
            const RecordSensorConfigOption(),
          },
          values: [
            SensorConfigurationOpenEarableV2Value(
              frequencyHz: 100.0,
              frequencyIndex: 0,
              options: {
                const StreamSensorConfigOption(),
                const RecordSensorConfigOption(),
              },
            ),
            SensorConfigurationOpenEarableV2Value(
              frequencyHz: 800.0,
              frequencyIndex: 1,
              options: {
                const StreamSensorConfigOption(),
                const RecordSensorConfigOption(),
              },
            ),
            SensorConfigurationOpenEarableV2Value(
              frequencyHz: 100.0,
              frequencyIndex: 0,
              options: {const RecordSensorConfigOption()},
            ),
            SensorConfigurationOpenEarableV2Value(
              frequencyHz: 800.0,
              frequencyIndex: 1,
              options: {const RecordSensorConfigOption()},
            ),
            SensorConfigurationOpenEarableV2Value(
              frequencyHz: 100.0,
              frequencyIndex: 0,
              options: {const StreamSensorConfigOption()},
            ),
          ],
        );

  SensorConfigurationOpenEarableV2Value get streamAndRecord800 => values[1];

  @override
  void setConfiguration(SensorConfigurationOpenEarableV2Value configuration) {}
}

class _FakeConfigManager implements SensorConfigurationManager {
  _FakeConfigManager(this.config);

  final SensorConfiguration config;
  final reports = StreamController<
      Map<SensorConfiguration, SensorConfigurationValue>>.broadcast(sync: true);

  @override
  List<SensorConfiguration> get sensorConfigurations => [config];

  @override
  Stream<Map<SensorConfiguration, SensorConfigurationValue>>
      get sensorConfigurationStream => reports.stream;
}
