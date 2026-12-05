import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:open_wearable/l10n/app_l10n.dart';
import 'package:open_wearable/widgets/capture_shell/capture_shell_page.dart';
import 'package:open_wearable/widgets/sensors/configuration/sensor_configuration_view.dart';

const openEarableSensorSettingsPath = '/openearable-sensors';

/// OpenEarable sensor settings, entered from the OpenEarable connection
/// page. The stereo pair is configured jointly — one Apply Profiles action
/// pushes the same settings to both earbuds.
class OpenEarableSensorSettingsPage extends StatelessWidget {
  const OpenEarableSensorSettingsPage({super.key});

  void _openShellLiveData(BuildContext context) {
    captureShellTabRequest.value = 1;
    if (context.canPop()) {
      context.pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(context.tr('OpenEarable sensor settings'))),
      body: SafeArea(
        bottom: false,
        child: SensorConfigurationView(
          onSetConfigPressed: () => _openShellLiveData(context),
        ),
      ),
    );
  }
}
