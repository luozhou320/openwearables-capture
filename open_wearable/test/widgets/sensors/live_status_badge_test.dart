import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_wearable/widgets/sensors/values/live_status_badge.dart';

void main() {
  Widget host({bool receiving = true, bool disableAnimations = false}) {
    return MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: disableAnimations),
        child: Scaffold(
          body: Center(
            child: LiveStatusBadge(
              deviceName: 'Polar H10',
              status: receiving ? 'Receiving' : 'Disconnected',
              receiving: receiving,
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('Receiving uses an animated light and preserves semantics',
      (tester) async {
    await tester.pumpWidget(host());
    final light = find.byKey(const Key('live-status-breathing-light'));
    BoxDecoration decoration() =>
        tester.widget<Container>(light).decoration! as BoxDecoration;

    expect(light, findsOneWidget);
    expect(find.text('Receiving'), findsNothing);
    expect(
      find.bySemanticsLabel('Polar H10 status: Receiving'),
      findsOneWidget,
    );
    final initialAlpha = decoration().color!.a;
    await tester.pump(const Duration(milliseconds: 700));
    expect(decoration().color!.a, greaterThan(initialAlpha));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('reduced motion freezes the light and other states retain text',
      (tester) async {
    await tester.pumpWidget(host(disableAnimations: true));
    await tester.pumpAndSettle();
    final light = find.byKey(const Key('live-status-breathing-light'));
    BoxDecoration decoration() =>
        tester.widget<Container>(light).decoration! as BoxDecoration;
    final alpha = decoration().color!.a;
    await tester.pump(const Duration(seconds: 2));
    expect(decoration().color!.a, alpha);

    await tester.pumpWidget(host(receiving: false, disableAnimations: true));
    expect(light, findsNothing);
    expect(find.text('Disconnected'), findsOneWidget);
    expect(
      find.bySemanticsLabel('Polar H10 status: Disconnected'),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
