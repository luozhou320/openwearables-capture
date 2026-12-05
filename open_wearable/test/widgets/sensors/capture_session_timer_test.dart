import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_wearable/widgets/sensors/values/capture_session_timer.dart';

void main() {
  testWidgets('target and recovery sub-timers track protocol milestones',
      (tester) async {
    var elapsed = const Duration(minutes: 10);
    final start = DateTime(2026, 12, 4, 12);

    Widget build({bool recording = true}) => MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: CaptureSessionTimer(
                recording: recording,
                recordingStart: start,
                sessionElapsed: () => elapsed,
              ),
            ),
          ),
        );

    await tester.pumpWidget(build());
    expect(find.text('Session timer'), findsOneWidget);
    expect(find.byKey(const Key('capture-total-elapsed')), findsOneWidget);
    expect(find.text('00:10:00'), findsOneWidget);

    await tester.tap(find.byKey(const Key('start-target-hr-segment')));
    await tester.pump();
    expect(find.text('00:00:00'), findsOneWidget);

    elapsed = const Duration(minutes: 13, seconds: 59);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Target window opens in 00:00:01'), findsOneWidget);

    elapsed = const Duration(minutes: 14);
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.text('In the 4–6 min window · 00:02:00 left'),
      findsOneWidget,
    );
    expect(
      tester
          .widget<Semantics>(
            find.byKey(const Key('segment-milestone-4')),
          )
          .properties
          .label,
      '4 minute mark reached',
    );

    elapsed = const Duration(minutes: 16);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('4–6 min window complete'), findsOneWidget);
    await tester.tap(find.byKey(const Key('end-segment')));
    await tester.pump();
    expect(find.text('Completed sub-timers (1)'), findsOneWidget);

    await tester.tap(find.byKey(const Key('start-recovery-segment')));
    await tester.pump();
    elapsed = const Duration(minutes: 21);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Next check: 10 min in 00:05:00'), findsOneWidget);
    expect(
      tester
          .widget<Semantics>(
            find.byKey(const Key('segment-milestone-5')),
          )
          .properties
          .label,
      '5 minute mark reached',
    );

    elapsed = const Duration(minutes: 26);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Next check: 15 min in 00:05:00'), findsOneWidget);

    elapsed = const Duration(minutes: 31);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('5, 10 and 15 min checks reached'), findsOneWidget);
    await tester.tap(find.byKey(const Key('end-segment')));
    await tester.pump();
    expect(find.text('Completed sub-timers (2)'), findsOneWidget);

    await tester.tap(find.text('Completed sub-timers (2)'));
    await tester.pumpAndSettle();
    expect(find.text('1. Target HR · 00:06:00'), findsOneWidget);
    expect(find.text('2. Recovery · 00:15:00'), findsOneWidget);
    expect(find.text('Started at 00:10:00 total time'), findsOneWidget);
    expect(find.text('Started at 00:16:00 total time'), findsOneWidget);

    await tester.pumpWidget(build(recording: false));
    expect(find.text('Session timer'), findsNothing);
  });

  testWidgets('sub-timer controls fit a narrow screen and large text',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 760);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
          child: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(12),
              child: CaptureSessionTimer(
                recording: true,
                recordingStart: DateTime(2026, 12, 4),
                sessionElapsed: () => const Duration(minutes: 2),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('start-target-hr-segment')), findsOneWidget);
    expect(find.byKey(const Key('start-recovery-segment')), findsOneWidget);
  });
}
