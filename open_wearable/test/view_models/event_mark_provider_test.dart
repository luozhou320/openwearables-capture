import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:open_wearable/view_models/event_mark_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> _flush() async {
  // _load() hops a few microtasks even with the in-memory store.
  for (var i = 0; i < 10; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('seeds with the study defaults when nothing is stored', () async {
    SharedPreferences.setMockInitialValues({});
    final provider = EventMarkProvider();
    await _flush();
    expect(
      provider.marks.map((mark) => mark.id),
      [
        'exercise_start',
        'exercise_end',
        'auscultation',
        'cough',
        'wheeze',
        'dyspnea',
        'device_adjust',
      ],
    );
    expect(provider.marks.every((mark) => mark.builtin), isTrue);
  });

  test('addMark trims, rejects empty and duplicate names, persists',
      () async {
    SharedPreferences.setMockInitialValues({});
    final provider = EventMarkProvider();
    await _flush();

    expect(provider.addMark('   '), isNull);
    expect(
      provider.addMark('Cough'),
      isNull,
      reason: 'Duplicates of a builtin label are rejected.',
    );

    final added = provider.addMark(' 吸入剂 ');
    expect(added, isNotNull);
    expect(added!.label, '吸入剂');
    expect(added.builtin, isFalse);
    expect(added.id, startsWith('custom_'));
    expect(provider.marks.last.id, added.id);

    await _flush();
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('cockpit_event_marks_v1');
    expect(raw, isNotNull);
    final decoded = jsonDecode(raw!) as List;
    expect(decoded.length, EventMarkProvider.defaults.length + 1);
  });

  test('removeMark drops the chip but byId still resolves it for the '
      'last-mark line; restoreDefaults brings everything back', () async {
    SharedPreferences.setMockInitialValues({});
    final provider = EventMarkProvider();
    await _flush();

    provider.removeMark('cough');
    expect(provider.marks.any((mark) => mark.id == 'cough'), isFalse);
    expect(
      provider.byId('cough'),
      isNotNull,
      reason: 'A just-deleted mark must stay displayable.',
    );

    provider.restoreDefaults();
    expect(provider.marks.length, EventMarkProvider.defaults.length);
    expect(provider.marks.any((mark) => mark.id == 'cough'), isTrue);
  });

  test('a stored list wins over the defaults; an emptied list stays empty',
      () async {
    SharedPreferences.setMockInitialValues({
      'cockpit_event_marks_v1': jsonEncode([
        {'id': 'custom_1', 'label': 'Inhaler', 'builtin': false},
      ]),
    });
    final stored = EventMarkProvider();
    await _flush();
    expect(stored.marks.single.id, 'custom_1');

    SharedPreferences.setMockInitialValues({
      'cockpit_event_marks_v1': '[]',
    });
    final emptied = EventMarkProvider();
    await _flush();
    expect(emptied.marks, isEmpty);
  });

  test('a corrupted payload falls back to the defaults', () async {
    SharedPreferences.setMockInitialValues({
      'cockpit_event_marks_v1': '{not json',
    });
    final provider = EventMarkProvider();
    await _flush();
    expect(provider.marks.length, EventMarkProvider.defaults.length);
  });

  test('reorder moves a mark and persists the new order', () async {
    SharedPreferences.setMockInitialValues({});
    final provider = EventMarkProvider();
    await _flush();

    // onReorderItem semantics: the index already accounts for the removed
    // item, so moving index 0 to final position 2 is a plain (0, 2).
    provider.reorder(0, 2);
    expect(
      provider.marks.map((mark) => mark.id),
      [
        'exercise_end',
        'auscultation',
        'exercise_start',
        'cough',
        'wheeze',
        'dyspnea',
        'device_adjust',
      ],
    );

    // No-op and out-of-range calls leave the order untouched.
    provider.reorder(0, 0);
    provider.reorder(-1, 2);
    provider.reorder(99, 0);
    expect(provider.marks.first.id, 'exercise_end');

    await _flush();
    final prefs = await SharedPreferences.getInstance();
    final decoded =
        jsonDecode(prefs.getString('cockpit_event_marks_v1')!) as List;
    expect((decoded.first as Map)['id'], 'exercise_end');
    expect((decoded[2] as Map)['id'], 'exercise_start');
  });
}
