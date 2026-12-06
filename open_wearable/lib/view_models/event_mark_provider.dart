import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:open_wearable/l10n/app_l10n.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One-tap clinical event mark shown in the recording cockpit.
///
/// Built-in marks keep a translation key in [label] so they follow the app
/// locale; custom marks show [label] verbatim. The mark [id] becomes the
/// `mark_<id>` clock-anchor label in the session files, so it must stay
/// stable for the lifetime of the mark.
class EventMark {
  const EventMark({
    required this.id,
    required this.label,
    this.builtin = false,
  });

  final String id;
  final String label;
  final bool builtin;

  Map<String, Object?> toJson() => {
        'id': id,
        'label': label,
        'builtin': builtin,
      };

  static EventMark? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final label = json['label'];
    if (id is! String || id.isEmpty || label is! String || label.isEmpty) {
      return null;
    }
    return EventMark(id: id, label: label, builtin: json['builtin'] == true);
  }
}

/// Operator-maintained list of cockpit event marks. Seeded with the study
/// defaults, then fully user-managed: add custom marks, delete any mark,
/// restore the defaults. Persisted via SharedPreferences so the list
/// survives app restarts and is identical for every session.
class EventMarkProvider extends ChangeNotifier {
  EventMarkProvider({SharedPreferences? preferences})
      : _prefsOverride = preferences {
    unawaited(_load());
  }

  static const _prefsKey = 'cockpit_event_marks_v1';

  static const List<EventMark> defaults = [
    EventMark(id: 'exercise_start', label: 'Exercise start', builtin: true),
    EventMark(id: 'exercise_end', label: 'Exercise end', builtin: true),
    EventMark(id: 'auscultation', label: 'Auscultation', builtin: true),
    EventMark(id: 'cough', label: 'Cough', builtin: true),
    EventMark(id: 'wheeze', label: 'Wheeze', builtin: true),
    EventMark(id: 'dyspnea', label: 'Dyspnea', builtin: true),
    EventMark(id: 'device_adjust', label: 'Device adjustment', builtin: true),
  ];

  final SharedPreferences? _prefsOverride;
  SharedPreferences? _prefs;
  List<EventMark> _marks = List.of(defaults);

  List<EventMark> get marks => List.unmodifiable(_marks);

  Future<void> _load() async {
    try {
      final prefs = _prefsOverride ?? await SharedPreferences.getInstance();
      _prefs = prefs;
      final raw = prefs.getString(_prefsKey);
      if (raw != null) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          final parsed = decoded
              .map(EventMark.fromJson)
              .whereType<EventMark>()
              .toList();
          // An intentionally emptied list stays empty; only corrupted
          // payloads fall back to the defaults.
          _marks = parsed;
        }
      }
    } catch (_) {/* Unavailable or corrupted store: keep the defaults. */}
    notifyListeners();
  }

  Future<void> _persist() async {
    final prefs = _prefs;
    if (prefs == null) return;
    await prefs.setString(
      _prefsKey,
      jsonEncode(_marks.map((mark) => mark.toJson()).toList()),
    );
  }

  /// Adds a custom mark. Returns null for empty or duplicate names.
  EventMark? addMark(String label) {
    final trimmed = label.trim();
    if (trimmed.isEmpty) return null;
    if (_marks.any((mark) => mark.label == trimmed)) return null;
    final mark = EventMark(
      id: 'custom_${DateTime.now().millisecondsSinceEpoch}',
      label: trimmed,
    );
    _marks = [..._marks, mark];
    notifyListeners();
    unawaited(_persist());
    return mark;
  }

  void removeMark(String id) {
    _marks = _marks.where((mark) => mark.id != id).toList();
    notifyListeners();
    unawaited(_persist());
  }

  /// Moves a mark to a new position (ReorderableListView.onReorderItem
  /// semantics: the framework has already adjusted the index for the
  /// removed item, so this is a plain remove-then-insert).
  void reorder(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= _marks.length) return;
    if (newIndex < 0 || newIndex >= _marks.length) return;
    if (newIndex == oldIndex) return;
    final updated = List<EventMark>.of(_marks);
    updated.insert(newIndex, updated.removeAt(oldIndex));
    _marks = updated;
    notifyListeners();
    unawaited(_persist());
  }

  void restoreDefaults() {
    _marks = List.of(defaults);
    notifyListeners();
    unawaited(_persist());
  }

  EventMark? byId(String id) {
    for (final mark in _marks) {
      if (mark.id == id) return mark;
    }
    // A just-deleted mark can still be referenced by the "last mark" line.
    for (final mark in defaults) {
      if (mark.id == id) return mark;
    }
    return null;
  }

  /// Resolves a mark id to display text: built-ins translate, custom marks
  /// are verbatim, unknown ids (e.g. `segment_*` anchors) fall back to the
  /// translation of the id itself.
  String displayLabel(BuildContext context, String id) {
    final mark = byId(id);
    if (mark == null) return context.tr(id);
    return mark.builtin ? context.tr(mark.label) : mark.label;
  }
}
