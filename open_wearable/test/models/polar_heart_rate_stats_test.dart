import 'package:flutter_test/flutter_test.dart';
import 'package:open_wearable/models/polar_heart_rate_stats.dart';

void main() {
  test('uses configured HRmax and assigns every shared boundary once', () {
    const maximum = 200;
    expect(
      [99, 100, 119, 120, 140, 160, 180, 200, 201]
          .map((bpm) => PolarHeartRateStats.zoneForBpm(bpm, maximum)),
      [null, 1, 1, 2, 3, 4, 5, 5, null],
    );
  });

  test('display bounds match every integer bpm when HRmax is 188', () {
    const maximum = 188;
    final bounds = [
      for (var zone = 1; zone <= 5; zone++)
        PolarHeartRateStats.zoneBounds(zone, maximum),
    ];
    expect(bounds, [
      (min: 94, max: 112),
      (min: 113, max: 131),
      (min: 132, max: 150),
      (min: 151, max: 169),
      (min: 170, max: 188),
    ]);
    for (var bpm = 93; bpm <= 189; bpm++) {
      final index =
          bounds.indexWhere((zone) => bpm >= zone.min && bpm <= zone.max);
      expect(
        PolarHeartRateStats.zoneForBpm(bpm, maximum),
        index < 0 ? null : index + 1,
        reason: 'classification of $bpm bpm',
      );
    }
  });

  test('accumulates observed zone time and skips gaps and invalid contact', () {
    final stats = PolarHeartRateStats();
    for (final (bpm, seconds, segment) in [
      (100, 0, 1),
      (130, 1, 1),
      (145, 2, 1),
      (165, 10, 1),
      (180, 11, 2),
      (null, 12, 2),
      (90, 13, 2),
      (180, 15, 2),
    ]) {
      stats.observe(bpm, Duration(seconds: seconds), segment);
    }
    expect(stats.averageBpm, closeTo(990 / 7, 0.001));
    expect(stats.peakBpm, 180);
    final distribution = stats.timeInZones(200);
    expect(
      distribution.zones.map((duration) => duration.inSeconds),
      [1, 1, 0, 0, 0],
    );
    expect(distribution.outside, const Duration(seconds: 2));
    expect(
      PolarHeartRateStats.validBpm({
        'bpm': 210,
        'contact_supported': true,
        'contact': false,
      }),
      isNull,
    );
  });
}
