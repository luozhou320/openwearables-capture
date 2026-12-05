import 'package:flutter/material.dart';
import 'package:flutter_platform_widgets/flutter_platform_widgets.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_l10n.dart';
import '../../models/elastech_ble_diagnostic.dart';
import '../../view_models/sensor_recorder_provider_facade.dart';
import '../sensors/local_recorder/elastech_monitor.dart';
import '../sensors/sensor_page_spacing.dart';
import '../sensors/values/live_data_graph_settings.dart';
import '../sensors/values/polar_h10_live_chart.dart';
import 'connection_cards.dart';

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
                ? '${context.tr('Bluetooth')} · ${context.tr(elastechConnectionLabel(ble!))}'
                : '${context.tr('Bluetooth')} · ${context.tr(polarConnectionLabel(polar))}',
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () =>
              context.push(isBelt ? elastechDevicePath : polarH10DevicePath),
        ),
      ),
    );
  }
}

class ElasTechDevicePage extends StatelessWidget {
  const ElasTechDevicePage({super.key});

  @override
  Widget build(BuildContext context) {
    final ble = context.read<SensorRecorderProvider>().elastechBleInput;
    return _CaptureDevicePage(
      title: 'Connect Devices',
      children: [
        const ElasTechConnectionCard(),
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

class PolarH10DevicePage extends StatelessWidget {
  const PolarH10DevicePage({super.key});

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

    return _CaptureDevicePage(
      title: 'Connect Devices',
      children: [
        const PolarConnectionCard(),
        const SizedBox(height: SensorPageSpacing.sectionGap),
        _DeviceControlCard(
          title: 'Recording options',
          children: [
            StatefulBuilder(
              builder: (context, setState) => SwitchListTile.adaptive(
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
              Text(
                context.tr(title),
                style: Theme.of(context).textTheme.titleMedium,
              ),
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
