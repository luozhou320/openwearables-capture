/// Accumulates observed heart rate and time between valid consecutive readings.
class PolarHeartRateStats {
  static const maxGap = Duration(seconds: 3);

  int _count = 0;
  int _sum = 0;
  int? _peakBpm;
  int? get peakBpm => _peakBpm;
  final Map<int, Duration> _timeAtBpm = {};
  ({int bpm, Duration time, int segment})? _previous;

  double? get averageBpm => _count == 0 ? null : _sum / _count;

  void breakContinuity() => _previous = null;

  void observe(int? bpm, Duration time, int segment) {
    final previous = _previous;
    if (bpm == null || bpm <= 0) {
      _previous = null;
      return;
    }
    _count++;
    _sum += bpm;
    if (_peakBpm == null || bpm > _peakBpm!) _peakBpm = bpm;
    _previous = (bpm: bpm, time: time, segment: segment);
    if (previous == null || previous.segment != segment) return;
    final interval = time - previous.time;
    if (interval <= Duration.zero || interval > maxGap) return;
    _timeAtBpm.update(
      previous.bpm,
      (total) => total + interval,
      ifAbsent: () => interval,
    );
  }

  static int? validBpm(Map<dynamic, dynamic> sample) {
    final value = sample['bpm'] as int?;
    if (sample['contact_supported'] == true && sample['contact'] == false) {
      return null;
    }
    return value != null && value > 0 ? value : null;
  }

  /// Integer bpm thresholds for the five Polar heart-rate zones.
  static int _zoneStartBpm(int zone, int maximumBpm) =>
      (maximumBpm * (zone + 4) + 9) ~/ 10;

  static ({int min, int max}) zoneBounds(int zone, int maximumBpm) => (
        min: _zoneStartBpm(zone, maximumBpm),
        max: zone == 5 ? maximumBpm : _zoneStartBpm(zone + 1, maximumBpm) - 1,
      );

  static int? zoneForBpm(int bpm, int maximumBpm) {
    if (maximumBpm <= 0 ||
        bpm < _zoneStartBpm(1, maximumBpm) ||
        bpm > maximumBpm) {
      return null;
    }
    final decile = bpm * 10 ~/ maximumBpm;
    return decile >= 9 ? 5 : decile - 4;
  }

  ({List<Duration> zones, Duration outside}) timeInZones(int maximumBpm) {
    final zones = List.filled(5, Duration.zero);
    var outside = Duration.zero;
    for (final entry in _timeAtBpm.entries) {
      final zone = zoneForBpm(entry.key, maximumBpm);
      if (zone == null) {
        outside += entry.value;
      } else {
        zones[zone - 1] += entry.value;
      }
    }
    return (zones: zones, outside: outside);
  }
}
