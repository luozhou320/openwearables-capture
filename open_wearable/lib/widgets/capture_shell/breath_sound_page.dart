import 'package:flutter/material.dart';
import 'package:open_wearable/l10n/app_l10n.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:open_wearable/widgets/app_toast.dart';
import 'package:open_wearable/widgets/sensors/configuration/microphone_configuration_card.dart';
import 'package:provider/provider.dart';

const breathSoundPath = '/breath-sound';

/// Breath-sound capture setup: pick the DJI Mic 2 USB receiver (or another
/// microphone) used to record tracheal breath sounds into the phone session.
/// Opened from the readiness wall's Breath sound tile.
class BreathSoundPage extends StatefulWidget {
  const BreathSoundPage({super.key});

  @override
  State<BreathSoundPage> createState() => _BreathSoundPageState();
}

class _BreathSoundPageState extends State<BreathSoundPage> {
  bool _applying = false;

  Future<void> _apply() async {
    if (_applying) return;
    setState(() => _applying = true);
    try {
      final recorder = context.read<SensorRecorderProvider>();
      final applied = await recorder.applySelectedAudioInputSource();
      if (!mounted) return;
      AppToast.show(
        context,
        message: context.tr(
          applied
              ? 'Microphone setting applied.'
              : 'No pending sensor settings to apply.',
        ),
        type: applied ? AppToastType.success : AppToastType.info,
      );
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(context.tr('Connect Devices'))),
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(
                context.tr(
                  'The DJI Mic 2 USB receiver captures tracheal breath sounds alongside the earbud SD sessions.',
                ),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
              ),
            ),
            const MicrophoneConfigurationCard(),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _applying ? null : _apply,
              child: Text(context.tr('Apply Profiles')),
            ),
          ],
        ),
      ),
    );
  }
}
