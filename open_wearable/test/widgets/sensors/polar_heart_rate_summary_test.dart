import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_wearable/widgets/sensors/values/polar_heart_rate_summary.dart';

void main() {
  test('heartbeat period follows the measured heart rate', () {
    expect(
      PolarHeartbeatIcon.periodForBpm(60),
      const Duration(seconds: 1),
    );
    expect(
      PolarHeartbeatIcon.periodForBpm(120),
      const Duration(milliseconds: 500),
    );
    expect(
      PolarHeartbeatIcon.periodForBpm(180),
      const Duration(milliseconds: 333, microseconds: 333),
    );
  });

  testWidgets('heartbeat animates only when motion is enabled', (tester) async {
    Widget build({required bool disableAnimations}) => MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: disableAnimations),
            child: const Center(
              child: PolarHeartbeatIcon(bpm: 72, color: Colors.red),
            ),
          ),
        );

    await tester.pumpWidget(build(disableAnimations: false));
    await tester.pump();
    expect(tester.hasRunningAnimations, isTrue);

    await tester.pumpWidget(build(disableAnimations: true));
    await tester.pump();
    expect(tester.hasRunningAnimations, isFalse);
    expect(find.byIcon(Icons.favorite), findsOneWidget);
  });
}
