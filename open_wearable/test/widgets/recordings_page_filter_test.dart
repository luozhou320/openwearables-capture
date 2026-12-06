import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_wearable/models/app_locale_settings.dart';
import 'package:open_wearable/theme/app_theme.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:open_wearable/widgets/capture_shell/recordings_page.dart';
import 'package:provider/provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('folder name parsing', () {
    test('participant id and date come out of a full recording name', () {
      const name =
          'OpenWearables_Recording_P001-V04-R08_2026-12-06T15-37-11.810245';
      expect(recordingFolderParticipantId(name), 'P001');
      expect(recordingFolderDate(name), '2026-12-06');
    });

    test('unnamed (demo) recordings have a date but no participant', () {
      const name = 'OpenWearables_Recording_2026-12-06T19-44-59.217381';
      expect(recordingFolderParticipantId(name), isNull);
      expect(recordingFolderDate(name), '2026-12-06');
    });

    test('legacy folders without a timestamp parse to null', () {
      expect(recordingFolderParticipantId('OpenWearables_Recording_demo'),
          isNull);
      expect(recordingFolderDate('OpenWearables_Recording_demo'), isNull);
    });
  });

  group('recordings page filters', () {
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late Directory storageRoot;

    setUp(() async {
      storageRoot =
          await Directory.systemTemp.createTemp('recordings_filter_test_');
      messenger.setMockMethodCallHandler(pathChannel, (call) async {
        return storageRoot.path;
      });
      final recordings = Directory('${storageRoot.path}/Recordings')
        ..createSync(recursive: true);
      for (final name in [
        'OpenWearables_Recording_P001-V04-R08_2026-12-06T15-37-11.810245',
        'OpenWearables_Recording_P002-V01-R01_2026-12-05T10-00-00.000000',
        'OpenWearables_Recording_2026-12-04T09-00-00.000000',
      ]) {
        Directory('${recordings.path}/$name').createSync();
      }
    });

    tearDown(() async {
      messenger.setMockMethodCallHandler(pathChannel, null);
      await storageRoot.delete(recursive: true);
    });

    Future<void> pumpPage(WidgetTester tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(400, 1400);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => SensorRecorderProvider()),
          ],
          child: MaterialApp(
            locale: AppLocaleSettings.chinese,
            supportedLocales: AppLocaleSettings.supportedLocales,
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            theme: AppTheme.instrumentTheme(),
            home: const Scaffold(body: RecordingsPage()),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
    }

    Future<void> pickFromDropdown(
      WidgetTester tester,
      Key dropdownKey,
      String option,
    ) async {
      await tester.tap(find.byKey(dropdownKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text(option).last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    const p001Name =
        'OpenWearables_Recording_P001-V04-R08_2026-12-06T15-37-11.810245';
    const p002Name =
        'OpenWearables_Recording_P002-V01-R01_2026-12-05T10-00-00.000000';
    const demoName = 'OpenWearables_Recording_2026-12-04T09-00-00.000000';

    testWidgets('filter by participant, then combine with a date',
        (tester) async {
      await pumpPage(tester);
      expect(find.text(p001Name), findsOneWidget);
      expect(find.text(p002Name), findsOneWidget);
      expect(find.text(demoName), findsOneWidget);
      // No count line while nothing is filtered.
      expect(find.byKey(const Key('recordings-filter-count')), findsNothing);

      await pickFromDropdown(
        tester,
        const Key('recordings-filter-participant'),
        'P001',
      );
      expect(find.text(p001Name), findsOneWidget);
      expect(find.text(p002Name), findsNothing);
      expect(find.text(demoName), findsNothing);
      expect(find.text('共 3 段 · 显示 1 段'), findsOneWidget);

      // Combining with a date that has no P001 recording empties the list.
      await pickFromDropdown(
        tester,
        const Key('recordings-filter-date'),
        '2026-12-05',
      );
      expect(find.text(p001Name), findsNothing);
      expect(find.text('没有符合筛选条件的录制'), findsOneWidget);
      expect(find.text('共 3 段 · 显示 0 段'), findsOneWidget);

      // Back to all participants: the date filter alone shows P002.
      await pickFromDropdown(
        tester,
        const Key('recordings-filter-participant'),
        '全部受试者',
      );
      expect(find.text(p002Name), findsOneWidget);
      expect(find.text(p001Name), findsNothing);
      expect(find.text('共 3 段 · 显示 1 段'), findsOneWidget);
    });

    testWidgets('unassigned filter shows only recordings without a '
        'participant', (tester) async {
      await pumpPage(tester);
      await pickFromDropdown(
        tester,
        const Key('recordings-filter-participant'),
        '未关联受试者',
      );
      expect(find.text(demoName), findsOneWidget);
      expect(find.text(p001Name), findsNothing);
      expect(find.text(p002Name), findsNothing);

      await pickFromDropdown(
        tester,
        const Key('recordings-filter-date'),
        '2026-12-06',
      );
      expect(find.text(demoName), findsNothing);
      expect(find.text('没有符合筛选条件的录制'), findsOneWidget);
    });
  });
}
