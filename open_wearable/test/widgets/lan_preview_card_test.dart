import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_wearable/models/lan_preview/lan_preview_controller.dart';
import 'package:open_wearable/models/lan_preview/lan_preview_state.dart';
import 'package:open_wearable/models/lan_preview/lan_preview_server.dart';
import 'package:open_wearable/widgets/settings/lan_preview_card.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  testWidgets('settings switch starts and stops the read-only preview',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final controller = LanPreviewController(autoInitialize: false, port: 0);
    addTearDown(() async {
      controller.dispose();
      await Future<void>.delayed(Duration.zero);
    });
    await controller.initialize();
    await LanPreviewAssets.load();
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: controller,
        child: const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(child: LanPreviewCard()),
          ),
        ),
      ),
    );
    expect(find.text('Read-only LAN Preview'), findsOneWidget);
    expect(find.text('Off'), findsOneWidget);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);

    Future<void> waitForState(LanPreviewState expected) async {
      for (var attempt = 0;
          attempt < 200 && controller.state != expected;
          attempt++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      if (controller.state != expected) {
        fail('Preview did not reach $expected: ${controller.error}');
      }
      await tester.pump();
    }

    await tester.tap(find.byType(Switch));
    await tester.pump();
    await waitForState(LanPreviewState.running);
    expect(controller.enabled, isTrue);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
    expect(find.textContaining('On ·'), findsOneWidget);
    expect(find.textContaining('no remote connect'), findsOneWidget);

    await tester.tap(find.byType(Switch));
    await tester.pump();
    await waitForState(LanPreviewState.disabled);
    expect(controller.enabled, isFalse);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    expect(find.text('Off'), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
  });
}
