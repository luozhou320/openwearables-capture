import 'package:flutter/material.dart';
import 'package:flutter_platform_widgets/flutter_platform_widgets.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_l10n.dart';
import '../../models/elastech_ble_diagnostic.dart';
import '../../models/polar_sdk_controller.dart';
import '../../view_models/sensor_recorder_provider_facade.dart';
import '../../view_models/wearables_provider.dart';
import '../sensors/local_recorder/elastech_monitor.dart';
import '../sensors/sensor_page_spacing.dart';
import '../sensors/values/live_data_graph_settings.dart';
import '../sensors/values/polar_h10_live_chart.dart';

const elastechDevicePath = '/device-detail/elastech';
const polarH10DevicePath = '/device-detail/polar-h10';

/// Peer entries in Devices, visible even before the hardware is connected.
class CaptureDeviceRow extends StatelessWidget {
  const CaptureDeviceRow.elastech({
    super.key,
    required this.recorder,
    this.margin,
  }) : isBelt = true;

  const CaptureDeviceRow.polar({
    super.key,
    required this.recorder,
    this.margin,
  }) : isBelt = false;

  final SensorRecorderProvider recorder;
  final EdgeInsetsGeometry? margin;
  final bool isBelt;

  @override
  Widget build(BuildContext context) {
    final ble = recorder.elastechBleInput;
    final polar = recorder.polarSdk;
    return ListenableBuilder(
      listenable: isBelt ? ble! : polar,
      builder: (context, _) => Card(
        margin: margin ??
            const EdgeInsets.only(bottom: SensorPageSpacing.sectionGap),
        child: ListTile(
          leading: Icon(
            isBelt ? Icons.air : Icons.monitor_heart_outlined,
          ),
          title: Text(
            isBelt ? 'ElasTech' : 'Polar H10',
            style: Theme.of(context)
                .textTheme
                .bodyLarge
                ?.copyWith(fontWeight: FontWeight.bold),
          ),
          subtitle: Text(
            isBelt
                ? '${context.tr('Bluetooth')} · ${context.tr(_elastechStatus(ble!))}'
                : '${context.tr('Bluetooth')} · ${context.tr(_polarStatus(polar))}',
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () =>
              context.push(isBelt ? elastechDevicePath : polarH10DevicePath),
        ),
      ),
    );
  }
}

String _elastechStatus(ElasTechBleDiagnosticController ble) {
  if (ble.connecting) return 'Connecting…';
  if (ble.connected && !ble.notificationReady) return 'Preparing data…';
  return ble.connected ? 'Connected' : 'Not connected';
}

String _polarStatus(PolarSdkController polar) {
  if (polar.reconnecting) return 'Reconnecting…';
  if (polar.connecting) return 'Connecting…';
  if (polar.scanning) return 'Scanning…';
  return polar.connected ? 'Connected' : 'Not connected';
}

class ElasTechDevicePage extends StatefulWidget {
  const ElasTechDevicePage({super.key});

  @override
  State<ElasTechDevicePage> createState() => _ElasTechDevicePageState();
}

class _ElasTechDevicePageState extends State<ElasTechDevicePage> {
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
    final locked = context.select<SensorRecorderProvider, bool>(
      (recorder) => recorder.isRecordingLocked,
    );
    return _CaptureDevicePage(
      title: 'ElasTech',
      children: [
        if (ble != null)
          ListenableBuilder(
            listenable: ble,
            builder: (context, _) => _DeviceControlCard(
              title: 'Bluetooth connection',
              children: [
                Text(
                  [
                    _elastechStatus(ble),
                    if (ble.selectedDevice case final id?) id,
                  ].map(context.tr).join(' · '),
                ),
                Text(
                  context.tr(
                    'Connects automatically to your ElasTech respiration belt. Power on until the green light stays on, then press M for the blue light.',
                  ),
                ),
                if ((_actionError ?? ble.error) case final error?)
                  _DeviceError(message: error),
                _ConnectionActions(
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
            ),
          ),
        if (ble != null) ...[
          const SizedBox(height: SensorPageSpacing.sectionGap),
          LiveDataGraphSettingsBuilder(
            builder: (context, settings) => ElasTechLiveCard(
              input: ble,
              settings: settings,
              numericOnly: true,
            ),
          ),
        ],
      ],
    );
  }
}

class ElasTechLiveCard extends StatelessWidget {
  const ElasTechLiveCard({
    super.key,
    required this.input,
    required this.settings,
    this.compact = false,
    this.numericOnly = false,
  });

  final ElasTechBleDiagnosticController input;
  final LiveDataGraphSettings settings;
  final bool compact;
  final bool numericOnly;

  @override
  Widget build(BuildContext context) {
    if (!settings.liveUpdatesEnabled && !numericOnly) {
      return _DeviceControlCard(
        title: 'ElasTech · Live Data',
        children: [
          TextButton(
            onPressed: () => context.push('/settings/general'),
            child: Text(context.tr('Live graphs disabled. Open settings')),
          ),
        ],
      );
    }
    final monitor = ElasTechMonitor(
      telemetry: input.telemetry,
      livePreview: true,
      compact: compact,
      numericOnly: numericOnly,
    );
    if (settings.hideGraphsWithoutData && !numericOnly) {
      return ListenableBuilder(
        listenable: input.telemetry,
        builder: (context, _) => input.telemetry.belt == null
            ? _DeviceControlCard(
                title: context.tr('ElasTech · Live Data'),
                children: [Text(context.tr('Waiting for belt data'))],
              )
            : monitor,
      );
    }
    return monitor;
  }
}

class PolarH10DevicePage extends StatefulWidget {
  const PolarH10DevicePage({super.key});

  @override
  State<PolarH10DevicePage> createState() => _PolarH10DevicePageState();
}

class _PolarH10DevicePageState extends State<PolarH10DevicePage> {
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
    final recording = context.select<SensorRecorderProvider, bool>(
      (recorder) => recorder.isRecording,
    );
    final legacyPolar = context.select<WearablesProvider, bool>(
      (provider) => provider.wearables
          .any((device) => device.name.toLowerCase().startsWith('polar')),
    );

    return _CaptureDevicePage(
      title: 'Polar H10',
      children: [
        ListenableBuilder(
          listenable: polar,
          builder: (context, _) => _DeviceControlCard(
            title: 'Bluetooth connection',
            children: [
              Text(
                [
                  _polarStatus(polar),
                  if (polar.deviceId case final id?) id,
                ].map(context.tr).join(' · '),
              ),
              Text(
                context.tr(
                  'Moisten the strap electrodes and wear the H10 before connecting. Keep the strap snug against your chest.',
                ),
              ),
              if (polar.connected && polar.battery != null)
                Text(
                  context.trFormat(
                    'Battery: {level}%',
                    {'level': polar.battery!},
                  ),
                ),
              if (polar.deviceTimeSet case final bool set when polar.connected)
                Text(
                  context.tr(
                    set ? 'Device clock set' : 'Device clock could not be set',
                  ),
                ),
              if (legacyPolar)
                const Text(
                  'Disconnect the standard Bluetooth Polar connection in Devices to use the Polar SDK.',
                ),
              if ((_actionError ?? polar.error) case final error?)
                _DeviceError(message: error),
              _ConnectionActions(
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
          ),
        ),
        const SizedBox(height: SensorPageSpacing.sectionGap),
        _DeviceControlCard(
          title: 'Recording options',
          children: [
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: Text(context.tr('Record raw ECG and acceleration')),
              subtitle: Text(
                context.tr(
                  'Requests ECG at 130 Hz and acceleration at 200 Hz for Live Data and recording. Heart rate and RR intervals are always included when connected.',
                ),
              ),
              value: polar.recordWaveforms,
              onChanged: locked
                  ? null
                  : (value) => setState(() => polar.recordWaveforms = value),
            ),
          ],
        ),
        const SizedBox(height: SensorPageSpacing.sectionGap),
        LiveDataGraphSettingsBuilder(
          builder: (context, settings) => PolarH10LiveChart(
            polar: polar,
            settings: settings,
            recorder: recorder,
            recording: recording,
            compact: true,
          ),
        ),
      ],
    );
  }
}

class _ConnectionActions extends StatelessWidget {
  const _ConnectionActions({
    required this.deviceName,
    required this.connected,
    required this.connecting,
    required this.disabled,
    required this.onConnect,
    required this.onDisconnect,
  });

  final String deviceName;
  final bool connected;
  final bool connecting;
  final bool disabled;
  final VoidCallback onConnect;
  final VoidCallback onDisconnect;

  @override
  Widget build(BuildContext context) {
    if (connecting) {
      return Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          OutlinedButton.icon(
            onPressed: null,
            icon: const Icon(Icons.bluetooth_searching),
            label: Text(context.tr('Connecting…')),
          ),
          OutlinedButton(
            onPressed: disabled ? null : onDisconnect,
            child: Text(context.tr('Cancel')),
          ),
        ],
      );
    }
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        if (connected)
          OutlinedButton(
            onPressed: disabled ? null : onDisconnect,
            child: Text(
              context.trFormat('Disconnect {device}', {'device': deviceName}),
            ),
          )
        else
          OutlinedButton.icon(
            onPressed: disabled ? null : onConnect,
            icon: const Icon(Icons.bluetooth_searching),
            label: Text(
              context.trFormat('Connect {device}', {'device': deviceName}),
            ),
          ),
      ],
    );
  }
}

class _CaptureDevicePage extends StatelessWidget {
  const _CaptureDevicePage({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => PlatformScaffold(
        appBar: PlatformAppBar(title: Text(context.tr(title))),
        body: SafeArea(
          top: false,
          child: ListView(
            padding: SensorPageSpacing.pagePaddingWithBottomInset(context),
            children: children,
          ),
        ),
      );
}

class _DeviceControlCard extends StatelessWidget {
  const _DeviceControlCard({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(context.tr(title),
                  style: Theme.of(context).textTheme.titleMedium),
              for (final child in children)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: child,
                ),
            ],
          ),
        ),
      );
}

class _DeviceError extends StatelessWidget {
  const _DeviceError({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) => Text(
        context.tr(message),
        style: TextStyle(color: Theme.of(context).colorScheme.error),
      );
}
