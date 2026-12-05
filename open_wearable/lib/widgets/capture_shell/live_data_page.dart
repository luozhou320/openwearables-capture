import 'package:flutter/material.dart';
import 'package:open_wearable/l10n/app_l10n.dart';
import 'package:open_wearable/widgets/sensors/values/sensor_values_page.dart';

/// Standalone dock destination for the live sensor graphs, lifted out of the
/// Sensors page so waveforms are one tap away during a session.
class LiveDataPage extends StatelessWidget {
  const LiveDataPage({super.key});

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      bottom: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
            child: Text(
              context.tr('Live Data'),
              style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
            ),
          ),
          const Expanded(child: SensorValuesPage()),
        ],
      ),
    );
  }
}
