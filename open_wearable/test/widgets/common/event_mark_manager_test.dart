import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_wearable/view_models/event_mark_provider.dart';
import 'package:open_wearable/widgets/common/event_mark_manager.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _wrap(EventMarkProvider provider) {
  return ChangeNotifierProvider<EventMarkProvider>.value(
    value: provider,
    child: const MaterialApp(
      home: Scaffold(body: EventMarkManagerSheet()),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Phone-sized surface: the sheet caps its list at 35% of the screen
  // height, and the default 800x600 test surface would lazily skip the
  // off-screen rows we assert on.
  void usePhoneSurface(WidgetTester tester) {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
  }

  testWidgets('every row has a drag handle; deleting removes the row',
      (tester) async {
    usePhoneSurface(tester);
    SharedPreferences.setMockInitialValues({});
    final provider = EventMarkProvider();
    await tester.pumpWidget(_wrap(provider));
    await tester.pumpAndSettle();

    for (final mark in EventMarkProvider.defaults) {
      expect(find.byKey(Key('event-mark-drag-${mark.id}')), findsOneWidget);
      expect(find.byKey(Key('event-mark-delete-${mark.id}')), findsOneWidget);
    }

    await tester.tap(find.byKey(const Key('event-mark-delete-cough')));
    await tester.pumpAndSettle();
    expect(provider.marks.any((mark) => mark.id == 'cough'), isFalse);
    expect(find.byKey(const Key('event-mark-row-cough')), findsNothing);
  });

  testWidgets('dragging a handle reorders the marks', (tester) async {
    usePhoneSurface(tester);
    SharedPreferences.setMockInitialValues({});
    final provider = EventMarkProvider();
    await tester.pumpWidget(_wrap(provider));
    await tester.pumpAndSettle();

    await tester.drag(
      find.byKey(const Key('event-mark-drag-exercise_start')),
      const Offset(0, 96),
    );
    await tester.pumpAndSettle();

    expect(provider.marks.first.id, isNot('exercise_start'));
    expect(
      provider.marks.map((mark) => mark.id),
      contains('exercise_start'),
      reason: 'A reorder moves the mark, it never drops it.',
    );
  });

  testWidgets('adding a custom mark appends it at the end', (tester) async {
    usePhoneSurface(tester);
    SharedPreferences.setMockInitialValues({});
    final provider = EventMarkProvider();
    await tester.pumpWidget(_wrap(provider));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('event-mark-name-field')),
      '吸入剂',
    );
    await tester.tap(find.byKey(const Key('event-mark-add')));
    await tester.pumpAndSettle();

    expect(provider.marks.last.label, '吸入剂');
    expect(provider.marks.last.builtin, isFalse);
    expect(
      find.byKey(Key('event-mark-drag-${provider.marks.last.id}')),
      findsOneWidget,
    );
  });
}
