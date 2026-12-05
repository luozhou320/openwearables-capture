import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_wearable/models/capture_telemetry.dart';
import 'package:open_wearable/models/polar_sdk_controller.dart';
import 'package:open_wearable/theme/app_theme.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/research_dashboard.dart';

void main() {
  for (final dark in [false, true]) {
    testWidgets(
        'dashboard distinguishes missing hardware and demo (${dark ? 'dark' : 'light'})',
        (tester) async {
      tester.view.resetPhysicalSize();
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 1700);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final polar = PolarSdkController();
      final telemetry = CaptureTelemetry();
      addTearDown(polar.dispose);
      addTearDown(telemetry.dispose);
      const previews = bool.fromEnvironment('CAPTURE_PREVIEWS');
      if (previews) {
        const fontPath = String.fromEnvironment('CAPTURE_FONT');
        await tester.runAsync(() async {
          final bytes = await File(fontPath).readAsBytes();
          for (final family in ['Roboto', 'Ahem']) {
            await (FontLoader(family)
                  ..addFont(Future.value(ByteData.sublistView(bytes))))
                .load();
          }
          await (FontLoader('MaterialIcons')
                ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
              .load();
        });
      }
      var theme = dark ? AppTheme.darkTheme() : AppTheme.lightTheme();
      if (previews) {
        // Widget tests replace the platform fallback font with Ahem. Keep the
        // application button styling, but resolve that fallback for previews.
        final style = theme.outlinedButtonTheme.style!;
        theme = theme.copyWith(
          outlinedButtonTheme: OutlinedButtonThemeData(
            style: style.copyWith(
              textStyle: WidgetStateProperty.resolveWith(
                (states) => style.textStyle!.resolve(states)!.copyWith(
                      fontFamily: 'Roboto',
                    ),
              ),
            ),
          ),
        );
      }
      final key = GlobalKey();
      var demo = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: SizedBox(
              child: StatefulBuilder(
                builder: (context, setState) {
                  return ListView(
                    children: [
                      RepaintBoundary(
                        key: key,
                        child: ResearchDashboard(
                          polar: polar,
                          telemetry: telemetry,
                          wearables: const [],
                          recording: false,
                          busy: false,
                          demo: demo,
                          onDemoChanged: (value) =>
                              setState(() => demo = value),
                          beltEnabled: true,
                          beltStatus: null,
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('DEVICE INPUT'), findsOneWidget);
      expect(find.byIcon(Icons.air), findsOneWidget);
      expect(
        find.text('Not connected'),
        findsOneWidget,
      );
      expect(
        find.text('Connected'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      if (previews) {
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final image = await boundary.toImage();
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await File(
            '/private/tmp/research-dashboard-${dark ? 'dark' : 'light'}.png',
          ).writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }
      await tester
          .ensureVisible(find.widgetWithText(SwitchListTile, 'Demo replay'));
      await tester.pump();
      await tester.tap(find.widgetWithText(SwitchListTile, 'Demo replay'));
      await tester.pump();
      expect(find.text('DEMO · SYNTHETIC'), findsOneWidget);
      expect(
        find.textContaining('Generated test signals only'),
        findsOneWidget,
      );
      expect(find.text('Connect Polar H10'), findsNothing);
      expect(find.text('Connect ElasTech'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('dashboard remains readable at 320 px with large text',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 2400);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final polar = PolarSdkController();
    final telemetry = CaptureTelemetry();
    addTearDown(polar.dispose);
    addTearDown(telemetry.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: Scaffold(
            body: ListView(
              children: [
                ResearchDashboard(
                  polar: polar,
                  telemetry: telemetry,
                  wearables: const [],
                  recording: false,
                  busy: false,
                  demo: false,
                  onDemoChanged: (_) {},
                  beltEnabled: false,
                  beltStatus: null,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
