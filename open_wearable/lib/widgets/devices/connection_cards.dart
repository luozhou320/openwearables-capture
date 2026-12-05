import 'package:flutter/material.dart';
import 'package:open_wearable/l10n/app_l10n.dart';
import 'package:open_wearable/models/elastech_ble_diagnostic.dart';
import 'package:open_wearable/models/polar_sdk_controller.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:open_wearable/view_models/wearables_provider.dart';
import 'package:open_wearable/widgets/devices/device_connection_card.dart';
import 'package:provider/provider.dart';

/// Shared status-label vocabulary for the ElasTech controller.
String elastechConnectionLabel(ElasTechBleDiagnosticController ble) {
  if (ble.connecting) return 'Connecting…';
  if (ble.connected && !ble.notificationReady) return 'Preparing data…';
  return ble.connected ? 'Connected' : 'Not connected';
}

/// Shared status-label vocabulary for the Polar SDK controller.
String polarConnectionLabel(PolarSdkController polar) {
  if (polar.reconnecting) return 'Reconnecting…';
  if (polar.connecting) return 'Connecting…';
  if (polar.scanning) return 'Scanning…';
  return polar.connected ? 'Connected' : 'Not connected';
}

/// Self-contained ElasTech connection card with the unified skeleton and
/// action vocabulary. Renders nothing on platforms without the BLE input.
class ElasTechConnectionCard extends StatefulWidget {
  const ElasTechConnectionCard({super.key});

  @override
  State<ElasTechConnectionCard> createState() => _ElasTechConnectionCardState();
}

class _ElasTechConnectionCardState extends State<ElasTechConnectionCard> {
  bool _busy = false;
  String? _actionError;

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _actionError = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) {
        setState(() {
          _actionError = error is StateError ? error.message : error.toString();
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final recorder = context.read<SensorRecorderProvider>();
    final ble = recorder.elastechBleInput;
    if (ble == null) return const SizedBox.shrink();
    final locked = context.select<SensorRecorderProvider, bool>(
      (recorder) => recorder.isRecordingLocked,
    );
    return ListenableBuilder(
      listenable: ble,
      builder: (context, _) {
        final status = ble.connected && ble.notificationReady
            ? ConnectionStatus.connected
            : (ble.connecting || ble.connected)
                ? ConnectionStatus.connecting
                : ConnectionStatus.notConnected;
        return DeviceConnectionCard(
          icon: Icons.air,
          title: 'ElasTech',
          status: status,
          statusLabel: ble.connected && !ble.notificationReady
              ? 'Preparing data…'
              : null,
          children: [
            Text(
              [
                elastechConnectionLabel(ble),
                if (ble.selectedDevice case final id?) id,
              ].map(context.tr).join(' · '),
            ),
            Text(
              context.tr(
                'Connects automatically to your ElasTech respiration belt. Power on until the green light stays on, then press M for the blue light.',
              ),
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
            if ((_actionError ?? ble.error) case final error?)
              DeviceConnectionError(message: error),
            ConnectionActions(
              deviceName: 'ElasTech',
              connected: ble.connected,
              connecting: ble.connecting,
              disabled: locked || _busy,
              onConnect: () => _run(ble.connectSmartH),
              onDisconnect: () => _run(ble.disconnect),
            ),
            if (_busy ||
                ble.connecting ||
                (ble.connected && !ble.notificationReady))
              const LinearProgressIndicator(),
          ],
        );
      },
    );
  }
}

/// Self-contained Polar H10 connection card with the unified skeleton and
/// action vocabulary.
class PolarConnectionCard extends StatefulWidget {
  const PolarConnectionCard({super.key});

  @override
  State<PolarConnectionCard> createState() => _PolarConnectionCardState();
}

class _PolarConnectionCardState extends State<PolarConnectionCard> {
  bool _busy = false;
  String? _actionError;

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _actionError = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) {
        setState(() {
          _actionError = error is StateError ? error.message : error.toString();
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final recorder = context.read<SensorRecorderProvider>();
    final polar = recorder.polarSdk;
    final locked = context.select<SensorRecorderProvider, bool>(
      (recorder) => recorder.isRecordingLocked,
    );
    final legacyPolar = context.select<WearablesProvider, bool>(
      (provider) => provider.wearables
          .any((device) => device.name.toLowerCase().startsWith('polar')),
    );
    return ListenableBuilder(
      listenable: polar,
      builder: (context, _) {
        final inFlight = polar.scanning || polar.connecting || polar.reconnecting;
        return DeviceConnectionCard(
          icon: Icons.monitor_heart_outlined,
          title: 'Polar H10',
          status: polar.connected
              ? ConnectionStatus.connected
              : inFlight
                  ? ConnectionStatus.connecting
                  : ConnectionStatus.notConnected,
          statusLabel: polar.connected ? null : polarConnectionLabel(polar),
          children: [
            Text(
              [
                polarConnectionLabel(polar),
                if (polar.deviceId case final id?) id,
              ].map(context.tr).join(' · '),
            ),
            Text(
              context.tr(
                'Moisten the strap electrodes and wear the H10 before connecting. Keep the strap snug against your chest.',
              ),
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
            if (polar.connected && polar.battery != null)
              Text(
                context.trFormat(
                  'Battery: {level}%',
                  {'level': polar.battery!},
                ),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            if (polar.deviceTimeSet case final bool set when polar.connected)
              Text(
                context.tr(
                  set ? 'Device clock set' : 'Device clock could not be set',
                ),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            if (legacyPolar)
              Text(
                context.tr(
                  'Disconnect the standard Bluetooth Polar connection in Devices to use the Polar SDK.',
                ),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.error,
                    ),
              ),
            if ((_actionError ?? polar.error) case final error?)
              DeviceConnectionError(message: error),
            ConnectionActions(
              deviceName: 'Polar H10',
              connected: polar.deviceId != null,
              connecting: polar.connecting || polar.scanning,
              disabled: locked || _busy || legacyPolar,
              onConnect: () => _run(() => polar.scan(autoConnect: true)),
              onDisconnect: () => _run(polar.disconnect),
            ),
            if (polar.scanning || polar.connecting || _busy)
              const LinearProgressIndicator(),
          ],
        );
      },
    );
  }
}
