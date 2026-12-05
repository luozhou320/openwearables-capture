import 'dart:collection';

/// A bounded, UI-only view of the raw samples already received from the H10.
/// Samples without a device timestamp are ignored rather than assigned a time.
abstract interface class PolarWaveformSample {
  int get timestampNs;
  int get connectionSegment;
}

class PolarEcgSample implements PolarWaveformSample {
  const PolarEcgSample({
    required this.timestampNs,
    required this.connectionSegment,
    required this.uv,
  });

  @override
  final int timestampNs;
  @override
  final int connectionSegment;
  final double uv;
}

class PolarAccSample implements PolarWaveformSample {
  const PolarAccSample({
    required this.timestampNs,
    required this.connectionSegment,
    required this.xMg,
    required this.yMg,
    required this.zMg,
  });

  @override
  final int timestampNs;
  @override
  final int connectionSegment;
  final double xMg;
  final double yMg;
  final double zMg;
}

class PolarWaveformPreview {
  static const window = Duration(seconds: 5);
  static const maxEcgSamples = 1024;
  static const maxAccSamples = 2048;
  static const _windowNs = 5 * 1000 * 1000 * 1000;

  final Queue<PolarEcgSample> _ecg = Queue();
  final Queue<PolarAccSample> _acc = Queue();
  int? _ecgSegment;
  int? _accSegment;
  int? _ecgRun;
  int? _accRun;

  /// Changes whenever a batch is accepted or the preview is cleared.
  int revision = 0;

  Iterable<PolarEcgSample> get ecgSamples => _ecg;
  Iterable<PolarAccSample> get accSamples => _acc;
  PolarEcgSample? get latestEcg => _ecg.lastOrNull;
  PolarAccSample? get latestAcc => _acc.lastOrNull;
  bool get hasSamples => _ecg.isNotEmpty || _acc.isNotEmpty;

  void acceptEvent(
    Map<String, dynamic> event, {
    required int fallbackConnectionSegment,
    required int fallbackStreamRunId,
  }) {
    final type = event['event'];
    if (type != 'ecg' && type != 'acc') return;
    final samples = event['samples'] as List? ?? const [];
    if (samples.isEmpty) return;
    final segment =
        event['connection_segment'] as int? ?? fallbackConnectionSegment;
    final run = event['stream_run_id'] as int? ?? fallbackStreamRunId;
    var changed = false;
    if (type == 'ecg') {
      if (_ecgSegment != segment || _ecgRun != run) {
        _ecg.clear();
        _ecgSegment = segment;
        _ecgRun = run;
      }
      for (final raw in samples) {
        if (raw is! Map) continue;
        final timestamp = raw['timestamp_ns'];
        final value = raw['uv'];
        if (timestamp is! int || !_finite(value)) continue;
        _ecg.add(
          PolarEcgSample(
            timestampNs: timestamp,
            connectionSegment: segment,
            uv: (value as num).toDouble(),
          ),
        );
        changed = true;
      }
      _trim(_ecg, maxEcgSamples);
    } else {
      if (_accSegment != segment || _accRun != run) {
        _acc.clear();
        _accSegment = segment;
        _accRun = run;
      }
      for (final raw in samples) {
        if (raw is! Map) continue;
        final timestamp = raw['timestamp_ns'];
        final x = raw['x_mg'];
        final y = raw['y_mg'];
        final z = raw['z_mg'];
        if (timestamp is! int || !_finite(x) || !_finite(y) || !_finite(z)) {
          continue;
        }
        _acc.add(
          PolarAccSample(
            timestampNs: timestamp,
            connectionSegment: segment,
            xMg: (x as num).toDouble(),
            yMg: (y as num).toDouble(),
            zMg: (z as num).toDouble(),
          ),
        );
        changed = true;
      }
      _trim(_acc, maxAccSamples);
    }
    if (changed) revision++;
  }

  void clear() {
    if (!hasSamples) return;
    _ecg.clear();
    _acc.clear();
    revision++;
  }

  static bool _finite(Object? value) => value is num && value.isFinite;

  static void _trim<T extends PolarWaveformSample>(
    Queue<T> samples,
    int maximum,
  ) {
    if (samples.isEmpty) return;
    final cutoff = samples.last.timestampNs - _windowNs;
    while (samples.length > 1 &&
        (samples.first.timestampNs < cutoff || samples.length > maximum)) {
      samples.removeFirst();
    }
  }
}
