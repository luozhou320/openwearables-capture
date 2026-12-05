/// One monotonic receipt clock for an entire capture, including USB startup.
///
/// UTC records the origin for provenance. Device clocks remain independent;
/// sharing this clock does not establish hardware synchronization accuracy.
class CaptureSessionClock {
  CaptureSessionClock() : startedUtc = DateTime.now().toUtc();

  static const domain = 'capture_session_monotonic';
  final DateTime startedUtc;
  final Stopwatch _stopwatch = Stopwatch()..start();

  int get elapsedMicroseconds => _stopwatch.elapsedMicroseconds;

  void stop() => _stopwatch.stop();
}
