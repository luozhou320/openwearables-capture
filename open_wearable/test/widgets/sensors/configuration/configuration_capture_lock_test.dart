import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_platform_widgets/flutter_platform_widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_earable_flutter/open_earable_flutter.dart';
import 'package:open_wearable/view_models/sensor_configuration_provider.dart';
import 'package:open_wearable/view_models/wearables_provider.dart';
import 'package:open_wearable/widgets/sensors/configuration/sensor_configuration_view.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:open_wearable/widgets/sensors/configuration/edge_recorder_prefix_row.dart';
import 'package:open_wearable/widgets/sensors/configuration/sensor_configuration_detail_view.dart';
import 'package:provider/provider.dart';

void main() {
  testWidgets(
    'Apply Profiles is disabled throughout the capture lock',
    (tester) async {
      final recorder = _Recorder()..setLocked(true);
      final wearables = WearablesProvider();
      addTearDown(recorder.dispose);
      addTearDown(wearables.dispose);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<SensorRecorderProvider>.value(
              value: recorder,
            ),
            ChangeNotifierProvider<WearablesProvider>.value(value: wearables),
          ],
          child: const MaterialApp(
            home: Scaffold(body: SensorConfigurationView()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<PlatformElevatedButton>(find.byType(PlatformElevatedButton))
            .onPressed,
        isNull,
      );
      recorder.setLocked(false);
      await tester.pump();
      expect(
        tester
            .widget<PlatformElevatedButton>(find.byType(PlatformElevatedButton))
            .onPressed,
        isNotNull,
      );
    },
    variant: TargetPlatformVariant({TargetPlatform.macOS}),
  );

  testWidgets(
      'capture locks both targets and rates without replacing the selection',
      (tester) async {
    final recorder = _Recorder();
    final config = _Configuration();
    final manager = _Manager(config);
    final settings =
        SensorConfigurationProvider(sensorConfigurationManager: manager)
          ..addSensorConfiguration(config, config.values[1]);
    addTearDown(() async {
      settings.dispose();
      recorder.dispose();
      await manager.reports.close();
    });
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<SensorRecorderProvider>.value(
            value: recorder,
          ),
          ChangeNotifierProvider<SensorConfigurationProvider>.value(
            value: settings,
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SensorConfigurationDetailView(sensorConfiguration: config),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    DropdownButtonFormField<SensorConfigurationValue> dropdown() => tester
        .widget(find.byType(DropdownButtonFormField<SensorConfigurationValue>));
    expect(dropdown().onChanged, isNotNull);
    expect(
      tester
          .widgetList<Switch>(find.byType(Switch))
          .every((s) => s.onChanged != null),
      isTrue,
    );
    expect(settings.getSelectedConfigurationValue(config), config.values[1]);

    recorder.setLocked(true);
    await tester.pump();
    expect(dropdown().onChanged, isNull);
    expect(
      tester
          .widgetList<Switch>(find.byType(Switch))
          .every((s) => s.onChanged == null),
      isTrue,
    );
    expect(
      find.text('Stop recording to change data targets or sampling rates.'),
      findsOneWidget,
    );
    expect(settings.getSelectedConfigurationValue(config), config.values[1]);

    recorder.setLocked(false);
    await tester.pump();
    expect(dropdown().onChanged, isNotNull);
    // Unlock restores every advertised rate, preserving the chosen 100 Hz.
    await tester
        .tap(find.byType(DropdownButtonFormField<SensorConfigurationValue>));
    await tester.pumpAndSettle();
    expect(find.text('25.00 Hz'), findsOneWidget);
    expect(find.text('100.00 Hz'), findsWidgets);
    expect(find.text('400.00 Hz'), findsOneWidget);
    expect(settings.getSelectedConfigurationValue(config), config.values[1]);
  });

  testWidgets('an already open prefix dialog cannot write once capture starts',
      (tester) async {
    final recorder = _Recorder();
    final edge = _Edge();
    addTearDown(recorder.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<SensorRecorderProvider>.value(
        value: recorder,
        child: MaterialApp(
          home: Scaffold(body: EdgeRecorderPrefixRow(manager: edge)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('On-Device Filename Prefix'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'do_not_write');
    recorder.setLocked(true);
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(edge.writes, 0);
    expect(edge.prefix, 'original');
    expect(
      find.text('Stop recording before changing the filename prefix.'),
      findsOneWidget,
    );
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('On-Device Filename Prefix'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(
      find.text('Filename prefix is locked while recording.'),
      findsOneWidget,
    );
  });
}

class _Recorder extends ChangeNotifier implements SensorRecorderProvider {
  bool _locked = false;
  @override
  bool get isRecordingLocked => _locked;
  void setLocked(bool value) {
    _locked = value;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Edge implements EdgeRecorderManager {
  String prefix = 'original';
  int writes = 0;
  @override
  Future<String> get filePrefix async => prefix;
  @override
  Future<void> setFilePrefix(String value) async {
    prefix = value;
    writes++;
  }
}

class _Configuration extends ConfigurableSensorConfiguration<
    SensorConfigurationOpenEarableV2Value> {
  _Configuration()
      : super(
          name: 'IMU',
          availableOptions: {
            const RecordSensorConfigOption(),
            const StreamSensorConfigOption(),
          },
          values: [
            for (final (index, rate) in [25.0, 100.0, 400.0].indexed)
              SensorConfigurationOpenEarableV2Value(
                frequencyHz: rate,
                frequencyIndex: index,
                options: {
                  const RecordSensorConfigOption(),
                  const StreamSensorConfigOption(),
                },
              ),
          ],
        );
  @override
  void setConfiguration(SensorConfigurationOpenEarableV2Value configuration) {}
}

class _Manager implements SensorConfigurationManager {
  _Manager(this.config);
  final _Configuration config;
  final reports = StreamController<
      Map<SensorConfiguration, SensorConfigurationValue>>.broadcast(sync: true);
  @override
  List<SensorConfiguration> get sensorConfigurations => [config];
  @override
  Stream<Map<SensorConfiguration, SensorConfigurationValue>>
      get sensorConfigurationStream => reports.stream;
}
