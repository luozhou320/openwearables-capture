import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_wearable/models/polar_waveform_preview.dart';
import 'package:open_wearable/widgets/sensors/values/polar_raw_waveform_charts.dart';

void main() {
  testWidgets('raw stream startup, retry and final failure stay visible',
      (tester) async {
    final preview = PolarWaveformPreview();

    Widget chart({
      Map<String, Map<String, dynamic>> states = const {},
      Map<String, String> warnings = const {},
      String? error,
    }) =>
        MaterialApp(
          home: Scaffold(
            body: PolarRawWaveformCharts(
              preview: preview,
              enabled: true,
              hideWithoutData: true,
              recording: false,
              waveformsRequested: true,
              streamStates: states,
              streamWarnings: warnings,
              streamError: error,
            ),
          ),
        );

    await tester.pumpWidget(chart(states: const {
      'ECG': {'state': 'starting'},
      'ACC': {'state': 'starting'},
    }));
    expect(find.byKey(const Key('polar-raw-startup-status')), findsOneWidget);
    expect(find.textContaining('Starting H10 ECG and acceleration'),
        findsOneWidget);

    await tester.pumpWidget(chart(
      warnings: const {
        'ECG': 'Raw stream startup attempt 1 of 3 failed. Retrying.',
        'ACC': 'Raw stream startup attempt 1 of 3 failed. Retrying.',
      },
      error: 'Transient start failure',
    ));
    expect(find.text('Raw stream startup attempt 1 of 3 failed. Retrying.'),
        findsOneWidget);
    expect(find.text('Transient start failure'), findsNothing);

    await tester.pumpWidget(chart(
      error: 'H10 raw streams could not start after 3 attempts: test failure',
    ));
    expect(
      find.text(
          'H10 raw streams could not start after 3 attempts: test failure'),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
