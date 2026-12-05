import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_wearable/models/app_locale_settings.dart';
import 'package:open_wearable/theme/app_theme.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/recording_countdown_overlay.dart';

void main() {
  Widget wrapApp({
    required Widget child,
    bool dark = false,
    bool disableAnimations = false,
    double textScale = 1.0,
  }) {
    return MaterialApp(
      locale: AppLocaleSettings.chinese,
      supportedLocales: AppLocaleSettings.supportedLocales,
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: dark ? AppTheme.darkTheme() : AppTheme.lightTheme(),
      home: MediaQuery(
        data: MediaQueryData(
          disableAnimations: disableAnimations,
          textScaler: TextScaler.linear(textScale),
        ),
        child: child,
      ),
    );
  }

  testWidgets(
      'full-screen countdown ticks 3-2-1, transitions to starting state, and closes when recording commits',
      (tester) async {
    final commitCompleter = Completer<void>();
    var commitCalls = 0;

    await tester.pumpWidget(
      wrapApp(
        child: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: FilledButton(
                onPressed: () {
                  unawaited(
                    showRecordingCountdownOverlay(
                      context: context,
                      participantSummary: 'P001 · 30岁',
                      labelGroupName: '中山三院 · 运动激发流程',
                      onCommitRecording: () {
                        commitCalls += 1;
                        return commitCompleter.future;
                      },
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

    await tester.tap(find.text('开始录制'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.byKey(const Key('fullscreen-recording-countdown')), findsOneWidget);
    expect(find.text('P001 · 30岁'), findsOneWidget);
    expect(find.text('中山三院 · 运动激发流程'), findsOneWidget);
    expect(find.text('准备开始录制'), findsOneWidget);
    expect(find.byKey(const Key('fullscreen-countdown-digit')), findsOneWidget);
    expect(find.text('3'), findsOneWidget);

    // Touch targets >= 48dp.
    expect(
      tester.getSize(find.byKey(const Key('fullscreen-countdown-cancel'))).height,
      greaterThanOrEqualTo(48),
    );
    expect(
      tester.getSize(find.byKey(const Key('fullscreen-countdown-start-now'))).height,
      greaterThanOrEqualTo(48),
    );

    // 3 -> 2 -> 1 -> starting devices.
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('2'), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    expect(find.text('1'), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    expect(commitCalls, 1);
    expect(find.text('正在启动设备…'), findsOneWidget);
    expect(find.byKey(const Key('fullscreen-countdown-cancel')), findsNothing);

    commitCompleter.complete();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('fullscreen-recording-countdown')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('full-screen countdown cancel closes without starting recording',
      (tester) async {
    var commitCalls = 0;

    await tester.pumpWidget(
      wrapApp(
        child: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: FilledButton(
                onPressed: () {
                  unawaited(
                    showRecordingCountdownOverlay(
                      context: context,
                      isDemo: true,
                      onCommitRecording: () async {
                        commitCalls += 1;
                      },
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

    await tester.tap(find.text('开始录制'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('演示 · 模拟数据'), findsOneWidget);

    await tester.tap(find.byKey(const Key('fullscreen-countdown-cancel')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('fullscreen-recording-countdown')), findsNothing);
    expect(commitCalls, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('full-screen countdown Start Now skips remaining wait',
      (tester) async {
    var commitCalls = 0;

    await tester.pumpWidget(
      wrapApp(
        child: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: FilledButton(
                onPressed: () {
                  unawaited(
                    showRecordingCountdownOverlay(
                      context: context,
                      onCommitRecording: () async {
                        commitCalls += 1;
                      },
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

    await tester.tap(find.text('开始录制'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    await tester.tap(find.byKey(const Key('fullscreen-countdown-start-now')));
    await tester.pumpAndSettle();

    expect(commitCalls, 1);
    expect(find.byKey(const Key('fullscreen-recording-countdown')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final config in [
    (name: '375px light large-text', size: const Size(375, 667), dark: false),
    (name: '375px dark large-text', size: const Size(375, 667), dark: true),
    (name: 'landscape phone', size: const Size(760, 375), dark: false),
  ]) {
    testWidgets('full-screen countdown fits cleanly in ${config.name}',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = config.size;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        wrapApp(
          dark: config.dark,
          disableAnimations: true,
          textScale: 1.3,
          child: RecordingCountdownScreen(
            participantSummary: 'P001 · 30岁',
            labelGroupName: '中山三院 · 运动激发流程',
            onCommitRecording: () async {},
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const Key('fullscreen-countdown-digit')), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Cleanly cancel so periodic timer is cancelled before teardown.
      await tester.tap(find.byKey(const Key('fullscreen-countdown-cancel')));
      await tester.pump();
    });
  }
}
