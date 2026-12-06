import 'dart:async';

import 'package:flutter/material.dart';
import 'package:open_wearable/l10n/app_l10n.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';

enum CaptureTimerSegmentKind { targetHeartRate, recovery }

extension CaptureTimerSegmentKindMeta on CaptureTimerSegmentKind {
  String get label => switch (this) {
        CaptureTimerSegmentKind.targetHeartRate => 'Target HR',
        CaptureTimerSegmentKind.recovery => 'Recovery',
      };

  String get subtitle => switch (this) {
        CaptureTimerSegmentKind.targetHeartRate => '4–6 min',
        CaptureTimerSegmentKind.recovery => '5 / 10 / 15 min',
      };

  List<int> get milestones => switch (this) {
        CaptureTimerSegmentKind.targetHeartRate => const [4, 6],
        CaptureTimerSegmentKind.recovery => const [5, 10, 15],
      };
}

class CaptureTimerActiveSegment {
  const CaptureTimerActiveSegment({
    required this.kind,
    required this.startedAt,
  });

  final CaptureTimerSegmentKind kind;
  final Duration startedAt;
}

class CaptureTimerCompletedSegment {
  const CaptureTimerCompletedSegment({
    required this.number,
    required this.kind,
    required this.startedAt,
    required this.duration,
  });

  final int number;
  final CaptureTimerSegmentKind kind;
  final Duration startedAt;
  final Duration duration;
}

/// Global session-only timer state shared across tabs while recording.
///
/// This tracks pacing milestones (Target HR 4–6 min, Recovery 5/10/15 min)
/// without mutating formal recording schemas or exported files.
class CaptureTimerController extends ChangeNotifier {
  CaptureTimerController({DateTime Function()? clock})
      : _clock = clock ?? _systemClock;

  final DateTime Function() _clock;
  SensorRecorderProvider? _boundRecorder;
  Timer? _ticker;
  bool _isRecording = false;
  DateTime? _sessionStart;
  Duration? Function()? _sessionElapsedProvider;
  Duration _elapsed = Duration.zero;
  CaptureTimerActiveSegment? _activeSegment;
  final List<CaptureTimerCompletedSegment> _completedSegments = [];
  final Set<int> _firedMilestones = {};
  String? _lastMarkId;
  Duration? _lastMarkAt;
  bool _isExpanded = true;

  static DateTime _systemClock() => DateTime.now();

  bool get isRecording => _isRecording;
  bool get isExpanded => _isExpanded;
  Duration get elapsed => _elapsed;
  CaptureTimerActiveSegment? get activeSegment => _activeSegment;
  List<CaptureTimerCompletedSegment> get completedSegments =>
      List.unmodifiable(_completedSegments);

  /// Most recent event mark, for the cockpit's "last mark" line.
  String? get lastMarkId => _lastMarkId;
  Duration? get lastMarkAt => _lastMarkAt;

  /// Milestones of the active segment that already fired (minutes).
  Set<int> get firedMilestones => Set.unmodifiable(_firedMilestones);

  Duration get segmentElapsed {
    final active = _activeSegment;
    if (active == null) return Duration.zero;
    final delta = _elapsed - active.startedAt;
    return delta >= Duration.zero ? delta : Duration.zero;
  }

  static String formatDuration(Duration duration) {
    String twoDigits(int value) => value.toString().padLeft(2, '0');
    return '${twoDigits(duration.inHours)}:'
        '${twoDigits(duration.inMinutes.remainder(60))}:'
        '${twoDigits(duration.inSeconds.remainder(60))}';
  }

  static String milestoneGuidance(
    BuildContext context,
    CaptureTimerSegmentKind kind,
    Duration elapsed,
  ) {
    if (kind == CaptureTimerSegmentKind.targetHeartRate) {
      const start = Duration(minutes: 4);
      const end = Duration(minutes: 6);
      if (elapsed < start) {
        return context.trFormat(
          'Target window opens in {time}',
          {'time': formatDuration(start - elapsed)},
        );
      }
      if (elapsed < end) {
        return context.trFormat(
          'In the 4–6 min window · {time} left',
          {'time': formatDuration(end - elapsed)},
        );
      }
      return context.tr('4–6 min window complete');
    }

    for (final minute in kind.milestones) {
      final mark = Duration(minutes: minute);
      if (elapsed < mark) {
        return context.trFormat(
          'Next check: {minute} min in {time}',
          {
            'minute': minute,
            'time': formatDuration(mark - elapsed),
          },
        );
      }
    }
    return context.tr('5, 10 and 15 min checks reached');
  }

  void bindRecorder(SensorRecorderProvider recorder) {
    if (!identical(_boundRecorder, recorder)) {
      _boundRecorder?.removeListener(_handleRecorderChanged);
      _boundRecorder = recorder;
      recorder.addListener(_handleRecorderChanged);
    }
    syncRecording(
      recording: recorder.isRecording,
      recordingStart: recorder.recordingStart,
      sessionElapsed: () => recorder.sessionElapsed,
      notify: false,
    );
  }

  void _handleRecorderChanged() {
    final recorder = _boundRecorder;
    if (recorder == null) return;
    syncRecording(
      recording: recorder.isRecording,
      recordingStart: recorder.recordingStart,
      sessionElapsed: () => recorder.sessionElapsed,
    );
  }

  void syncRecording({
    required bool recording,
    required DateTime? recordingStart,
    required Duration? Function() sessionElapsed,
    bool notify = true,
  }) {
    _sessionElapsedProvider = sessionElapsed;
    if (!recording) {
      final changed = _isRecording;
      _isRecording = false;
      _ticker?.cancel();
      _ticker = null;
      if (changed && notify) {
        notifyListeners();
      }
      return;
    }

    final start = recordingStart ?? _sessionStart ?? _clock();
    final isNewSession = !_isRecording || start != _sessionStart;
    if (isNewSession) {
      _isRecording = true;
      _sessionStart = start;
      _activeSegment = null;
      _completedSegments.clear();
      _firedMilestones.clear();
      _lastMarkId = null;
      _lastMarkAt = null;
      _isExpanded = true;
      _updateElapsed();
      _ticker?.cancel();
      _ticker = Timer.periodic(const Duration(milliseconds: 250), (_) {
        if (!_isRecording) return;
        final previous = _elapsed;
        _updateElapsed();
        _maybeFireMilestones();
        if (_elapsed != previous) {
          notifyListeners();
        }
      });
      if (notify) {
        notifyListeners();
      }
    }
  }

  void _updateElapsed() {
    final start = _sessionStart;
    if (start == null) return;
    final candidate = _sessionElapsedProvider?.call();
    final measured = candidate != null && candidate >= Duration.zero
        ? candidate
        : _clock().difference(start);
    _elapsed = measured >= Duration.zero ? measured : Duration.zero;
  }

  void startSegment(CaptureTimerSegmentKind kind) {
    if (!_isRecording) return;
    _updateElapsed();
    _activeSegment = CaptureTimerActiveSegment(kind: kind, startedAt: _elapsed);
    _firedMilestones.clear();
    recordMark('segment_start_${kind.name}');
  }

  void finishSegment() {
    final active = _activeSegment;
    if (active == null) return;
    _updateElapsed();
    _completedSegments.add(
      CaptureTimerCompletedSegment(
        number: _completedSegments.length + 1,
        kind: active.kind,
        startedAt: active.startedAt,
        duration: segmentElapsed,
      ),
    );
    recordMark('segment_end_${active.kind.name}');
    _activeSegment = null;
    _firedMilestones.clear();
    notifyListeners();
  }

  /// Records an operator event mark (e.g. `cough`) aligned to the shared
  /// session clock. Persisted as a clock anchor row by the recorder, so the
  /// mark can be mapped onto every device's clock domain during analysis.
  void recordMark(String markId) {
    if (!_isRecording) return;
    _updateElapsed();
    _lastMarkId = markId;
    _lastMarkAt = _elapsed;
    final recorder = _boundRecorder;
    if (recorder != null) {
      unawaited(
        recorder.recordSessionMark(markId).catchError((_) {}),
      );
    }
    notifyListeners();
  }

  void _maybeFireMilestones() {
    final active = _activeSegment;
    if (active == null) return;
    for (final minute in active.kind.milestones) {
      if (_firedMilestones.contains(minute)) continue;
      if (segmentElapsed >= Duration(minutes: minute)) {
        _firedMilestones.add(minute);
        recordMark('segment_${active.kind.name}_${minute}min');
      }
    }
  }

  void setExpanded(bool expanded) {
    if (_isExpanded == expanded) return;
    _isExpanded = expanded;
    notifyListeners();
  }

  void toggleExpanded() => setExpanded(!_isExpanded);

  @override
  void dispose() {
    _boundRecorder?.removeListener(_handleRecorderChanged);
    _boundRecorder = null;
    _ticker?.cancel();
    super.dispose();
  }
}
