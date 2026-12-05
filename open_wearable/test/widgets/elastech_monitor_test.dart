import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_wearable/models/capture_session_clock.dart';
import 'package:open_wearable/models/capture_telemetry.dart';
import 'package:open_wearable/theme/app_theme.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/elastech_monitor.dart';

class _Clock extends CaptureSessionClock {
  int timeUs = 0;
  @override
  int get elapsedMicroseconds => timeUs;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const previews = bool.fromEnvironment('CAPTURE_PREVIEWS');
  setUpAll(() async {
    if (!previews) return;
    const font = String.fromEnvironment('CAPTURE_FONT');
    final bytes = await File(font).readAsBytes();
    for (final family in ['Roboto', 'Ahem']) {
      await (FontLoader(family)
            ..addFont(Future.value(ByteData.sublistView(bytes))))
          .load();
    }
    await (FontLoader('MaterialIcons')
          ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
        .load();
  });

  final layouts = [
    (name: 'light', size: const Size(375, 900), dark: false, scale: 1.0),
    (name: 'dark', size: const Size(375, 900), dark: true, scale: 1.0),
    (name: 'landscape', size: const Size(900, 375), dark: false, scale: 1.0),
    (name: 'tablet', size: const Size(1024, 1366), dark: false, scale: 1.0),
    (name: 'large-text', size: const Size(375, 900), dark: false, scale: 2.0),
  ];
  for (final layout in layouts) {
    testWidgets('belt monitor ${layout.name}: layout, pause, stale and reset',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = layout.size;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final clock = _Clock();
      final telemetry = CaptureTelemetry()..reset(isDemo: true, clock: clock);
      addTearDown(telemetry.dispose);
      const replayPath = String.fromEnvironment('CAPTURE_CSV');
      if (previews && replayPath.isNotEmpty) {
        final lines =
            await tester.runAsync(() => File(replayPath).readAsLines());
        for (final line in lines!.skip(1)) {
          final fields = line.split(',');
          if (fields[2] != '"elastech_frame"') continue;
          clock.timeUs = int.parse(fields[0]);
          telemetry.observe(
            'USB export replay',
            'ELASTECH',
            [int.parse(fields[4])],
            elapsedUs: clock.timeUs,
            rateFieldRaw: int.parse(fields[5]),
          );
        }
      } else {
        for (var i = 0; i < 1200; i++) {
          clock.timeUs = i * 50000;
          telemetry.observe(
            'synthetic-belt',
            'ELASTECH',
            [9600 + 80 * math.sin(i * math.pi / 40)],
            elapsedUs: clock.timeUs,
            rateFieldRaw: i < 1000 ? 0 : 15,
          );
        }
      }
      final key = GlobalKey();
      if (previews && replayPath.isNotEmpty) {
        telemetry.demo = false;
        telemetry.finish();
      }
      var theme = layout.dark ? AppTheme.darkTheme() : AppTheme.lightTheme();
      if (previews) {
        final style = theme.outlinedButtonTheme.style!;
        theme = theme.copyWith(
          outlinedButtonTheme: OutlinedButtonThemeData(
            style: style.copyWith(
              textStyle: WidgetStateProperty.resolveWith(
                (states) => style.textStyle!
                    .resolve(states)!
                    .copyWith(fontFamily: 'Roboto'),
              ),
            ),
          ),
        );
      }
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: MediaQuery(
            data: MediaQueryData(
              textScaler: TextScaler.linear(layout.scale),
              disableAnimations: true,
            ),
            child: Scaffold(
              body: SafeArea(
                child: ListView(
                  padding: const EdgeInsets.all(12),
                  children: [
                    RepaintBoundary(
                      key: key,
                      child: ColoredBox(
                        color: theme.scaffoldBackgroundColor,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              previews && replayPath.isNotEmpty
                                  ? 'Saved-data replay · UI verification, no device connected'
                                  : 'Synthetic test data · no device connected',
                            ),
                            const SizedBox(height: 8),
                            ElasTechMonitor(telemetry: telemetry),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      expect(find.text('Raw waveform · last 50 s'), findsOneWidget);
      expect(find.text('Respiratory rate'), findsOneWidget);
      if (previews &&
          (layout.name == 'light' ||
              layout.name == 'dark' ||
              layout.name == 'tablet')) {
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 2);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await File('/private/tmp/elastech-monitor-${layout.name}.png')
              .writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }
      await tester.ensureVisible(find.text('Pause charts'));
      telemetry.active = true;
      await tester.pump();
      await tester.tap(find.text('Pause charts'));
      await tester.pump();
      expect(
        find.text('Charts paused. Recording is unaffected.'),
        findsOneWidget,
      );
      final count = telemetry.belt!.count;
      clock.timeUs += 50000;
      telemetry.observe(
        'USB export replay' == telemetry.belt!.device
            ? 'USB export replay'
            : 'synthetic-belt',
        'ELASTECH',
        [9700],
        elapsedUs: clock.timeUs,
        rateFieldRaw: 0,
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(telemetry.active, isTrue);
      expect(telemetry.belt!.count, count + 1);
      expect(find.text('Awaiting an estimate'), findsOneWidget);
      await tester.ensureVisible(find.text('30 s'));
      await tester.pump();
      await tester.tap(find.text('30 s'));
      await tester.pump();
      expect(find.text('Raw waveform · last 30 s'), findsOneWidget);
      clock.timeUs += 3000000;
      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('No recent data'), findsOneWidget);
      expect(find.text('Awaiting new data'), findsOneWidget);
      expect(tester.takeException(), isNull);
      telemetry.reset(isDemo: false, clock: _Clock());
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.text('Charts paused. Recording is unaffected.'),
        findsNothing,
      );
      expect(find.textContaining('Waiting for belt data'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('monitor keeps complete controls inline without a new route',
      (tester) async {
    final telemetry = CaptureTelemetry()..reset(isDemo: false);
    addTearDown(telemetry.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(children: [ElasTechMonitor(telemetry: telemetry)]),
        ),
      ),
    );
    expect(find.text('Full screen'), findsNothing);
    expect(find.byIcon(Icons.fullscreen), findsNothing);
    expect(find.text('Pause charts'), findsOneWidget);
    expect(find.text('Respiratory rate trend · last 3 min'), findsOneWidget);
    expect(find.widgetWithText(AppBar, 'ElasTech respiration'), findsNothing);
    expect(telemetry.active, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 300));
  });
}
