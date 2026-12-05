import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_wearable/models/elastech_ble_diagnostic.dart';
import 'package:open_wearable/models/polar_sdk_controller.dart';
import 'package:open_wearable/models/research_participant.dart';
import 'package:open_wearable/theme/app_theme.dart';
import 'package:open_wearable/view_models/label_provider.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:open_wearable/view_models/wearables_provider.dart';
import 'package:open_wearable/widgets/sensors/sensor_page.dart';
import 'package:open_wearable/widgets/sensors/values/live_data_graph_settings.dart';
import 'package:open_wearable/widgets/sensors/values/live_status_badge.dart';
import 'package:open_wearable/widgets/sensors/values/polar_h10_live_chart.dart';
import 'package:provider/provider.dart';

class _TestRecorder extends SensorRecorderProvider {
  _TestRecorder({super.participantDirectory, PolarSdkController? polar})
      : _polar = polar {
    elastechBleInput.addListener(notifyListeners);
  }

  final PolarSdkController? _polar;

  @override
  PolarSdkController get polarSdk => _polar ?? super.polarSdk;

  @override
  final ElasTechBleDiagnosticController elastechBleInput =
      ElasTechBleDiagnosticController();

  void setBeltConnected(bool connected) {
    elastechBleInput.connected = connected;
    elastechBleInput.notificationReady = connected;
    if (connected) {
      elastechBleInput.telemetry.reset(isDemo: false);
    } else {
      elastechBleInput.telemetry.finish(stopClock: false);
    }
    notifyListeners();
  }

  @override
  void dispose() {
    elastechBleInput.dispose();
    super.dispose();
  }
}

class _PreviewPolar extends PolarSdkController {
  final previewRequests = <bool>[];

  @override
  Future<void> setWaveformPreview(bool active) async {
    previewRequests.add(active);
  }
}

void _expectPolarBeforeBelt(WidgetTester tester) {
  final children = tester
      .widgetList<SliverList>(find.byType(SliverList))
      .map((list) => list.delegate)
      .whereType<SliverChildListDelegate>()
      .expand((delegate) => delegate.children)
      .toList();
  final polarIndex = children.indexWhere(
    (widget) => widget.key == const ValueKey('polar-h10-live'),
  );
  final beltIndex = children.indexWhere(
    (widget) => widget.key == const ValueKey('elastech-live'),
  );
  expect(polarIndex, greaterThanOrEqualTo(0));
  expect(beltIndex, greaterThanOrEqualTo(0));
  expect(
    polarIndex,
    lessThan(beltIndex),
    reason: 'Polar H10 must remain the first live sensor card',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const capturePreviews = bool.fromEnvironment('CAPTURE_PREVIEWS');
  setUpAll(() async {
    if (!capturePreviews) return;
    final bytes = await File(
      const String.fromEnvironment('CAPTURE_FONT'),
    ).readAsBytes();
    for (final family in ['Roboto', 'Ahem']) {
      await (FontLoader(family)
            ..addFont(Future.value(ByteData.sublistView(bytes))))
          .load();
    }
    await (FontLoader('MaterialIcons')
          ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
        .load();
  });
  testWidgets('only the full Polar card owns the raw preview request',
      (tester) async {
    final polar = _PreviewPolar()
      ..acceptEvent({
        'event': 'connected',
        'device': 'TEST-H10',
        'connection_segment': 1,
      });
    final recorder = _TestRecorder(polar: polar);
    addTearDown(recorder.dispose);
    addTearDown(polar.dispose);
    Widget build({required bool compact, bool recording = false}) =>
        ChangeNotifierProvider<SensorRecorderProvider>.value(
          value: recorder,
          child: MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: PolarH10LiveChart(
                  polar: polar,
                  settings: LiveDataGraphSettings.enabled,
                  recorder: recorder,
                  recording: recording,
                  compact: compact,
                ),
              ),
            ),
          ),
        );

    await tester.pumpWidget(build(compact: false));
    expect(polar.previewRequests, [true]);
    await tester.pumpWidget(build(compact: true));
    expect(polar.previewRequests, [true, false]);
    await tester.pumpWidget(build(compact: false));
    expect(polar.previewRequests, [true, false, true]);
    await tester.pumpWidget(build(compact: false, recording: true));
    // Session timer now lives in the global FloatingCaptureDock rather than
    // being embedded inside the Polar H10 Live Data card.
    expect(
      find.byKey(const ValueKey('capture-session-timer')),
      findsNothing,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    expect(polar.previewRequests, [true, false, true, false]);
  });

  for (final dark in [false, true]) {
    testWidgets(
      'Live Data plots BLE and Polar streams without an earable (${dark ? 'dark' : 'light'})',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize =
            dark ? const Size(760, 430) : const Size(375, 940);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final directory =
            Directory.systemTemp.createTempSync('participant_dialog_');
        addTearDown(() => directory.deleteSync(recursive: true));
        final recorder =
            _TestRecorder(participantDirectory: () async => directory);
        if (dark) {
          recorder.setResearchParticipant(
            ResearchParticipant(id: 'P-002', ageYears: 80),
          );
        }
        final wearables = WearablesProvider();
        addTearDown(recorder.dispose);
        addTearDown(wearables.dispose);
        if (!dark) {
          await tester.runAsync(recorder.loadResearchParticipants);
        }
        final previewKey = GlobalKey();
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<SensorRecorderProvider>.value(
                value: recorder,
              ),
              ChangeNotifierProvider<WearablesProvider>.value(value: wearables),
              ChangeNotifierProvider(create: (_) => LabelProvider(null)),
            ],
            child: MaterialApp(
              theme: dark ? AppTheme.darkTheme() : AppTheme.lightTheme(),
              home: MediaQuery(
                data: const MediaQueryData(
                  disableAnimations: true,
                  textScaler: TextScaler.linear(1.3),
                ),
                child: RepaintBoundary(
                  key: previewKey,
                  child: const SensorPage(),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Live Data'));
        await tester.pumpAndSettle();
        expect(find.text('No sensors connected'), findsOneWidget);

        final polar = recorder.polarSdk;
        polar.acceptEvent({
          'event': 'connected',
          'device': 'TEST-H10',
          'connection_segment': 1,
        });
        await tester.pump();
        expect(
          find.bySemanticsLabel('Polar H10 status: Waiting for heart rate'),
          findsOneWidget,
        );
        void receiveSamples() {
          for (final (bpm, rr) in [
            (72, [822]),
            (73, [817, 826]),
          ]) {
            polar.acceptEvent({
              'event': 'hr',
              'samples': [
                {'bpm': bpm, 'rr_ms': rr},
              ],
            });
          }
        }

        receiveSamples();
        await tester.pump();
        expect(
          find.bySemanticsLabel('Current heart rate, 73 beats per minute'),
          findsOneWidget,
        );
        expect(find.text('73'), findsOneWidget);
        final gauge = tester.getRect(find.text('73'));
        expect(gauge.center.dx, closeTo(tester.view.physicalSize.width / 2, 1));
        expect(
          gauge.bottom,
          lessThan(tester.getTopLeft(find.text('Avg · 60 s')).dy),
        );
        if (!dark) {
          final setup = find.text('Set participant');
          expect(setup, findsOneWidget);
          expect(find.textContaining('% of HRmax'), findsNothing);
          await tester.tap(setup);
          await tester.pumpAndSettle();
          await tester.tap(find.text('New Participant'));
          await tester.pumpAndSettle();
          Finder field(String label) => find.byWidgetPredicate(
                (widget) =>
                    widget is InputDecorator &&
                    widget.decoration.labelText == label,
              );
          Future<void> fill(String label, String value) async {
            final target = find.ancestor(
              of: field(label),
              matching: find.byType(TextFormField),
            );
            await tester.ensureVisible(target);
            await tester.enterText(target, value);
          }

          await fill('Full name', 'Test Participant');
          final birthYear = DateTime.now().year - 32;
          await fill('Birth year', birthYear.toString());
          await fill('Birth month', '1');
          await tester.ensureVisible(field('Sex'));
          await tester.tap(field('Sex'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Female').last);
          await tester.pumpAndSettle();
          await fill('Height (cm)', '160');
          await fill('Weight (kg)', '56');
          await tester.pump();
          expect(find.text('Estimated HRmax · 188 bpm'), findsOneWidget);
          await tester.runAsync(() async {
            await tester.tap(find.text('Save'));
            await Future<void>.delayed(const Duration(milliseconds: 50));
          });
          await tester.pumpAndSettle();
          expect(recorder.researchParticipant?.id, 'P001');
          await tester.tap(find.text('New Visit'));
          await tester.pumpAndSettle();
          expect(find.text('160'), findsOneWidget);
          expect(find.text('56'), findsOneWidget);
          await tester.runAsync(() async {
            await tester.tap(find.text('Start Visit'));
            await Future<void>.delayed(const Duration(milliseconds: 50));
          });
          await tester.pumpAndSettle();
          expect(recorder.participants.activeVisit?.id, 'P001-V01');
          expect(polar.heartRateHistory, isEmpty);
          expect(find.text('73'), findsNothing);
          expect(find.text('Edit participant'), findsOneWidget);
          receiveSamples();
          await tester.pump();
        }
        final polarStatus = find.byKey(const Key('polar-live-status'));
        expect(
          find.bySemanticsLabel('Polar H10 status: Receiving'),
          findsOneWidget,
        );
        final polarTitle = find.text('Polar H10 · Heart rate');
        final polarCard = find.ancestor(
          of: polarStatus,
          matching: find.byType(Card),
        );
        expect(
          tester.getRect(polarStatus).right,
          closeTo(tester.getRect(polarCard).right - 16, 1),
        );
        expect(
          tester.getCenter(polarStatus).dy,
          closeTo(tester.getCenter(polarTitle).dy, 1),
        );
        polar.acceptEvent({
          'event': 'ecg',
          'connection_segment': 1,
          'samples': [
            {'uv': -321, 'timestamp_ns': 123456789012345678},
            {'uv': 450, 'timestamp_ns': 123456789020037986},
          ],
        });
        polar.acceptEvent({
          'event': 'acc',
          'connection_segment': 1,
          'samples': [
            {
              'timestamp_ns': 123456789012345678,
              'x_mg': -300,
              'y_mg': 0,
              'z_mg': 400,
            },
            {
              'timestamp_ns': 123456789017345678,
              'x_mg': 0,
              'y_mg': 500,
              'z_mg': 1000,
            },
          ],
        });
        await tester.pump(const Duration(milliseconds: 300));
        final ratio = find.text(dark ? '52.1% of HRmax' : '38.8% of HRmax');
        expect(ratio, findsOneWidget);
        expect(tester.getTopLeft(ratio).dy, greaterThan(gauge.bottom));
        expect(find.text(dark ? 'Z1' : 'Below Z1'), findsOneWidget);
        expect(find.text('50–60%'), findsNothing);
        final zoneTile = find.text('Time in zones · 60 s');
        await Scrollable.ensureVisible(
          zoneTile.evaluate().single,
          alignment: 0.5,
        );
        await tester.pumpAndSettle();
        if (tester.getCenter(zoneTile).dy >
            tester.view.physicalSize.height - 20) {
          await tester.dragFrom(
            Offset(150, tester.view.physicalSize.height - 40),
            const Offset(0, -110),
          );
          await tester.pumpAndSettle();
        }
        await tester.tap(zoneTile);
        await tester.pumpAndSettle();
        expect(find.text('% of HRmax'), findsOneWidget);
        final zoneDetails = find.byKey(
          const PageStorageKey('polar-h10-time-in-zones'),
        );
        const ranges = ['50–60%', '60–70%', '70–80%', '80–90%', '90–100%'];
        for (final (index, range) in ranges.indexed) {
          final label = find.text(range);
          expect(label, findsOneWidget);
          final column = tester.getCenter(
            find.descendant(
              of: zoneDetails,
              matching: find.text('Z${index + 1}'),
            ),
          );
          expect(tester.getCenter(label).dx, closeTo(column.dx, 1));
        }
        await tester.tap(zoneTile);
        await tester.pumpAndSettle();
        expect(find.text('Peak · 60 s'), findsOneWidget);
        final heartChart = find.byKey(const Key('polar-heart-rate-chart'));
        expect(
          tester
              .widget<LineChart>(heartChart)
              .data
              .lineBarsData
              .single
              .spots
              .map((point) => point.y),
          [72, 73],
        );
        final ecgChart = find.byKey(const Key('polar-ecg-chart'));
        final ecgSpots =
            tester.widget<LineChart>(ecgChart).data.lineBarsData.single.spots;
        expect(ecgSpots.map((point) => point.y), [-321, 450]);
        expect(ecgSpots.first.x, closeTo(-0.007692308, 0.000000001));
        expect(ecgSpots.last.x, 0);
        for (final (key, values) in [
          ('polar-acc-x-chart', [-300.0, 0.0]),
          ('polar-acc-y-chart', [0.0, 500.0]),
          ('polar-acc-z-chart', [400.0, 1000.0]),
        ]) {
          final spots = tester
              .widget<LineChart>(find.byKey(Key(key)))
              .data
              .lineBarsData
              .single
              .spots;
          expect(spots.map((point) => point.y), values);
          expect(spots.first.x, closeTo(-0.005, 0.000000001));
          expect(spots.last.x, 0);
        }
        final rrTile = find.text('RR interval trend');
        await Scrollable.ensureVisible(
          rrTile.evaluate().single,
          alignment: 0.5,
        );
        await tester.pumpAndSettle();
        if (tester.getCenter(rrTile).dy >
            tester.view.physicalSize.height - 20) {
          await tester.dragFrom(
            Offset(150, tester.view.physicalSize.height - 40),
            const Offset(0, -140),
          );
          await tester.pumpAndSettle();
        }
        await tester.tap(rrTile);
        await tester.pumpAndSettle();
        final rrChart = find.byKey(const Key('polar-rr-chart'));
        expect(
          tester
              .widget<LineChart>(rrChart)
              .data
              .lineBarsData
              .single
              .spots
              .where((point) => point != FlSpot.nullSpot)
              .map((point) => point.y),
          [822, 817, 826],
        );
        final pauseRaw = find.text('Pause raw charts');
        await Scrollable.ensureVisible(
          pauseRaw.evaluate().single,
          alignment: 0.5,
        );
        await tester.pumpAndSettle();
        await tester.tap(pauseRaw);
        await tester.pump();
        polar.acceptEvent({
          'event': 'ecg',
          'connection_segment': 1,
          'samples': [
            {'uv': 500, 'timestamp_ns': 123456789027730294},
          ],
        });
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          tester
              .widget<LineChart>(ecgChart)
              .data
              .lineBarsData
              .single
              .spots
              .map((point) => point.y),
          [-321, 450],
        );
        await tester.tap(find.text('Resume raw charts'));
        await tester.pump();
        expect(
          tester
              .widget<LineChart>(ecgChart)
              .data
              .lineBarsData
              .single
              .spots
              .map((point) => point.y),
          [-321, 450, 500],
        );
        if (capturePreviews) {
          const baseTimestamp = 123456789027730294;
          polar.acceptEvent({
            'event': 'ecg',
            'connection_segment': 1,
            'samples': [
              for (var index = 1; index <= 650; index++)
                {
                  'timestamp_ns': baseTimestamp + index * 7692308,
                  'uv': 350 * math.sin(index / 8) + 100 * math.sin(index / 40),
                },
            ],
          });
          polar.acceptEvent({
            'event': 'acc',
            'connection_segment': 1,
            'samples': [
              for (var index = 1; index <= 1000; index++)
                {
                  'timestamp_ns': baseTimestamp + index * 5000000,
                  'x_mg': 500 * math.sin(index / 50),
                  'y_mg': 400 * math.cos(index / 70),
                  'z_mg': 900 + 100 * math.sin(index / 30),
                },
            ],
          });
          await tester.pump(const Duration(milliseconds: 300));
          for (final (name, chart) in [
            ('ecg', ecgChart),
            ('acc-z', find.byKey(const Key('polar-acc-z-chart'))),
          ]) {
            final boundary = chart
                .evaluate()
                .single
                .findAncestorRenderObjectOfType<RenderRepaintBoundary>()!;
            await tester.runAsync(() async {
              final image = await boundary.toImage(pixelRatio: 2);
              final bytes = await image.toByteData(
                format: ui.ImageByteFormat.png,
              );
              await File(
                '/private/tmp/openwearables-$name-${dark ? 'dark' : 'light'}.png',
              ).writeAsBytes(bytes!.buffer.asUint8List());
              image.dispose();
            });
          }
        }
        polar.acceptEvent({'event': 'connection_lost'});
        await tester.pump();
        expect(
          find.bySemanticsLabel('Polar H10 status: Reconnecting…'),
          findsOneWidget,
        );
        expect(ratio, findsNothing);
        expect(find.textContaining('Last reading'), findsOneWidget);
        expect(heartChart, findsOneWidget);
        expect(rrChart, findsOneWidget);
        expect(ecgChart, findsOneWidget);

        recorder.setBeltConnected(true);
        await tester.pump();
        _expectPolarBeforeBelt(tester);
        for (var scroll = 0; scroll < 5; scroll++) {
          await tester.dragFrom(
            Offset(150, tester.view.physicalSize.height * 0.55),
            const Offset(0, 500),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();
        final beltHeading = find.text('ElasTech respiration');
        for (var scroll = 0;
            beltHeading.evaluate().isEmpty && scroll < 12;
            scroll++) {
          await tester.dragFrom(
            Offset(150, tester.view.physicalSize.height * 0.55),
            const Offset(0, -350),
          );
          await tester.pump();
        }
        expect(beltHeading, findsOneWidget);
        await tester.ensureVisible(beltHeading);
        await tester.pumpAndSettle();
        expect(find.text('Waiting for belt data'), findsOneWidget);
        final telemetry = recorder.elastechBleInput.telemetry;
        telemetry.observe(
          'ElasTech BLE',
          'ELASTECH',
          [8430],
          elapsedUs: telemetry.nowUs,
          rateFieldRaw: 15,
        );
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text('Respiratory rate'), findsOneWidget);
        expect(find.text('15'), findsOneWidget);
        final beltStatus = tester.widget<LiveStatusBadge>(
          find.byKey(const Key('elastech-live-status')),
        );
        expect(beltStatus.status, 'Receiving');
        expect(beltStatus.receiving, isTrue);
        final beltStatusFinder = find.byKey(const Key('elastech-live-status'));
        final beltCard = find.ancestor(
          of: beltStatusFinder,
          matching: find.byType(Card),
        );
        expect(
          tester.getRect(beltStatusFinder).right,
          closeTo(tester.getRect(beltCard).right - 16, 1),
        );
        expect(
          tester.getCenter(beltStatusFinder).dy,
          closeTo(tester.getCenter(beltHeading).dy, 1),
        );
        expect(find.textContaining('Respiratory rate trend'), findsOneWidget);
        expect(find.text('Mean receive rate'), findsOneWidget);
        expect(find.text('Pause charts'), findsOneWidget);
        expect(find.text('Full screen'), findsNothing);
        recorder.setBeltConnected(false);
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text('Disconnected'), findsOneWidget);
        expect(find.textContaining('Last frame'), findsOneWidget);
        expect(find.text('Awaiting raw data'), findsNothing);
        expect(recorder.isRecording, isFalse);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
