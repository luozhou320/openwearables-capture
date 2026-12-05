import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_wearable/models/app_locale_settings.dart';
import 'package:open_wearable/models/research_participant.dart';
import 'package:open_wearable/models/research_participant_registry.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:open_wearable/widgets/settings/research_participant_dialog.dart';

class _FakeParticipantRecorder extends ChangeNotifier
    implements SensorRecorderProvider {
  _FakeParticipantRecorder(this._registry);

  ResearchParticipantRegistry _registry;

  @override
  ResearchParticipantRegistry get participants => _registry;

  @override
  ResearchParticipant? get researchParticipant {
    final active = _registry.activeVisit;
    if (active != null) return active.participant;
    final profile = _registry.selectedProfile;
    if (profile == null) return null;
    return ResearchParticipant(
      id: profile.id,
      ageYears: profile.ageAt(DateTime(2026, 12, 4)),
    );
  }

  @override
  bool get isParticipantChangePending => false;

  @override
  String? get participantLoadError => null;

  @override
  bool get isRecordingLocked => false;

  @override
  Future<void> loadResearchParticipants() async {}

  @override
  Future<void> selectParticipantProfile(String? id) async {
    _registry = _registry.select(id);
    notifyListeners();
  }

  @override
  Future<void> saveParticipantProfile(
    ResearchParticipantProfile profile,
  ) async {
    _registry = _registry.saveProfile(profile);
    notifyListeners();
  }

  @override
  Future<void> startParticipantVisit(double heightCm, double weightKg) async {
    _registry = _registry.startVisit(heightCm, weightKg, DateTime(2026, 12, 4));
    notifyListeners();
  }

  @override
  Future<void> resumeParticipantVisit() async {
    _registry = _registry.resumeLatestVisit();
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _localizedHost({
  required Locale locale,
  required SensorRecorderProvider recorder,
}) {
  return MaterialApp(
    locale: locale,
    supportedLocales: AppLocaleSettings.supportedLocales,
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: Scaffold(
      body: Builder(
        builder: (context) => ElevatedButton(
          onPressed: () => showResearchParticipantDialog(context, recorder),
          child: const Text('Open'),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets(
      'Chinese participant dialog translates UI and lets users select other participants when one is already selected',
      (tester) async {
    final recorder = _FakeParticipantRecorder(
      ResearchParticipantRegistry(
        profiles: const [
          ResearchParticipantProfile(
            id: 'P001',
            name: 'Alice',
            birthYear: 1990,
            birthMonth: 5,
            sex: ParticipantSex.female,
            heightCm: 165,
            weightKg: 55,
          ),
          ResearchParticipantProfile(
            id: 'P002',
            name: 'Bob',
            birthYear: 1988,
            birthMonth: 8,
            sex: ParticipantSex.male,
            heightCm: 175,
            weightKg: 70,
          ),
          ResearchParticipantProfile(
            id: 'P003',
            name: 'Carol',
            birthYear: 1995,
            birthMonth: 11,
            sex: ParticipantSex.female,
            heightCm: 162,
            weightKg: 52,
          ),
        ],
        selectedId: 'P003',
      ),
    );
    addTearDown(recorder.dispose);

    await tester.pumpWidget(
      _localizedHost(locale: AppLocaleSettings.chinese, recorder: recorder),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    // Chinese labels appear in the dialog.
    expect(find.text('受试者'), findsOneWidget);
    expect(find.text('选择受试者'), findsOneWidget);
    expect(find.text('新增受试者'), findsOneWidget);
    expect(find.text('编辑档案'), findsOneWidget);
    expect(find.text('新建访视'), findsOneWidget);
    expect(find.text('清除选择'), findsOneWidget);
    expect(find.text('完成'), findsOneWidget);
    expect(find.text('Select participant'), findsNothing);

    // Open the participant dropdown while P003 is already selected.
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();

    // Every participant is visible (not filtered out by the current selection).
    expect(find.text('P001 · Alice'), findsWidgets);
    expect(find.text('P002 · Bob'), findsWidgets);
    expect(find.text('P003 · Carol'), findsWidgets);

    // Switch to P001 · Alice.
    await tester.tap(find.text('P001 · Alice').last);
    await tester.pumpAndSettle();
    expect(recorder.participants.selectedProfile?.id, 'P001');

    // Switch again to P002 · Bob.
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('P002 · Bob').last);
    await tester.pumpAndSettle();
    expect(recorder.participants.selectedProfile?.id, 'P002');

    // Open New Participant form and verify Chinese fields + sex options.
    await tester.tap(find.text('新增受试者'));
    await tester.pumpAndSettle();
    expect(find.text('受试者编号 · P004'), findsOneWidget);
    expect(find.text('姓名'), findsOneWidget);
    expect(find.text('出生年份'), findsOneWidget);
    expect(find.text('出生月份'), findsOneWidget);
    expect(find.text('性别'), findsOneWidget);
    expect(find.text('身高（cm）'), findsOneWidget);
    expect(find.text('体重（kg）'), findsOneWidget);
    expect(find.text('取消'), findsOneWidget);
    expect(find.text('保存'), findsOneWidget);

    await tester.tap(find.byType(DropdownButtonFormField<ParticipantSex>));
    await tester.pumpAndSettle();
    expect(find.text('女'), findsWidgets);
    expect(find.text('男'), findsWidgets);
    expect(find.text('间性'), findsWidgets);
    expect(find.text('不愿透露'), findsWidgets);
    await tester.tap(find.text('女').last);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });
}
