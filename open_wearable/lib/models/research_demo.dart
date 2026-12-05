import 'dart:async';
import 'dart:math' as math;

/// Deterministic synthetic fixture replay. Cannot connect to physical devices.
class ResearchDemo {
  ResearchDemo(this.emit);
  final void Function(Map<String, dynamic>) emit;
  Timer? _timer;
  int _tick = 0;
  void start() {
    _timer = Timer.periodic(const Duration(milliseconds: 50), (_) {
      final t = _tick++ / 20;
      void sample(String device, String sensor, List<num> values) => emit({
            'event': 'demo_sample',
            'source': 'synthetic_demo',
            'device': device,
            'sensor': sensor,
            'values': values,
            'timestamp_us': (t * 1000000).round(),
            if (sensor == 'ELASTECH') 'rate_field_raw': t < 5 ? 0 : 15,
          });
      sample('DEMO-BELT', 'ELASTECH', [8000 + 600 * math.sin(t * math.pi / 2)]);
      for (final ear in ['LEFT', 'RIGHT']) {
        sample(
          'DEMO-$ear',
          'MICROPHONE',
          [900 * math.sin(t * 3), 500 * math.cos(t * 4)],
        );
        sample('DEMO-$ear', 'IMU', [0.1 * math.sin(t), 0, 9.81]);
      }
      if (_tick % 20 == 0) {
        emit({
          'event': 'hr',
          'source': 'synthetic_demo',
          'device': 'DEMO-H10',
          'samples': [
            {
              'bpm': 72,
              'rr_raw_1024': [853],
              'rr_ms': [833],
              'rr_available': true,
              'contact': true,
              'contact_supported': true,
            }
          ],
        });
      }
    });
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }
}
