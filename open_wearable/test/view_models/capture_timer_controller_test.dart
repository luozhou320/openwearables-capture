import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_wearable/view_models/capture_timer_controller.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';

class _MarkRecorder extends SensorRecorderProvider {
  _MarkRecorder(this._elapsed);

  final Duration Function() _elapsed;
  final List<String> marks = [];
  bool _recording = false;

  @override
  bool get isRecording => _recording;

  @override
  DateTime? get recordingStart =>
      _recording ? DateTime.fromMillisecondsSinceEpoch(0) : null;

  @override
  Duration? get sessionElapsed => _recording ? _elapsed() : null;

  @override
  Future<void> recordSessionMark(String markId) async {
    marks.add(markId);
  }

  void setRecording(bool value) {
    _recording = value;
    notifyListeners();
  }
}

void main() {
  test('segment start and finish write timeline marks', () {
    fakeAsync((async) {
      var elapsed = Duration.zero;
      final recorder = _MarkRecorder(() => elapsed);
      final controller = CaptureTimerController()..bindRecorder(recorder);
      recorder.setRecording(true);
      async.flushMicrotasks();

      controller.startSegment(CaptureTimerSegmentKind.targetHeartRate);
      expect(recorder.marks, ['segment_start_targetHeartRate']);

      elapsed = const Duration(minutes: 4, seconds: 30);
      controller.finishSegment();
      expect(
        recorder.marks,
        ['segment_start_targetHeartRate', 'segment_end_targetHeartRate'],
      );
      expect(controller.completedSegments.single.duration.inMinutes, 4);
      controller.dispose();
      recorder.dispose();
    });
  });

  test('recovery milestones fire exactly once at 5/10/15 minutes', () {
    fakeAsync((async) {
      var elapsed = Duration.zero;
      final recorder = _MarkRecorder(() => elapsed);
      final controller = CaptureTimerController()..bindRecorder(recorder);
      recorder.setRecording(true);
      async.flushMicrotasks();

      controller.startSegment(CaptureTimerSegmentKind.recovery);
      recorder.marks.clear();

      for (final minute in [5, 10, 15]) {
        elapsed = Duration(minutes: minute, seconds: 1);
        async.elapse(const Duration(milliseconds: 300));
        expect(
          recorder.marks,
          contains('segment_recovery_${minute}min'),
          reason: 'milestone $minute should fire',
        );
      }
      final fired = recorder.marks.length;
      elapsed = const Duration(minutes: 16);
      async.elapse(const Duration(seconds: 1));
      expect(recorder.marks.length, fired, reason: 'milestones fire once');
      controller.dispose();
      recorder.dispose();
    });
  });

  test('event marks carry session elapsed and reset per session', () {
    fakeAsync((async) {
      var elapsed = Duration.zero;
      final recorder = _MarkRecorder(() => elapsed);
      final controller = CaptureTimerController()..bindRecorder(recorder);

      // Ignored while not recording.
      controller.recordMark('cough');
      expect(recorder.marks, isEmpty);

      recorder.setRecording(true);
      async.flushMicrotasks();
      elapsed = const Duration(minutes: 2, seconds: 5);
      controller.recordMark('cough');
      expect(recorder.marks, ['cough']);
      expect(controller.lastMarkId, 'cough');
      expect(controller.lastMarkAt, const Duration(minutes: 2, seconds: 5));

      // A new session clears the last-mark state.
      recorder.setRecording(false);
      async.flushMicrotasks();
      recorder.setRecording(true);
      async.flushMicrotasks();
      expect(controller.lastMarkId, isNull);
      controller.dispose();
      recorder.dispose();
    });
  });
}
