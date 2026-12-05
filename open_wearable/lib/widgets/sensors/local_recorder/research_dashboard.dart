import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:open_earable_flutter/open_earable_flutter.dart';
import 'package:open_wearable/l10n/app_l10n.dart';
import '../../../models/capture_telemetry.dart';
import '../../../models/polar_sdk_controller.dart';
import 'elastech_monitor.dart';

/// Acquisition dashboard. Connected, receiving, stale and demo are distinct states.
class ResearchDashboard extends StatefulWidget {
  const ResearchDashboard({
    super.key,
    required this.polar,
    required this.telemetry,
    required this.wearables,
    required this.recording,
    required this.busy,
    required this.demo,
    required this.onDemoChanged,
    required this.beltEnabled,
    required this.beltStatus,
    this.usesEarableSdStorage = false,
    this.recordPhoneAudio = false,
    this.audioInputLabel,
    this.audioInputSelectionPending = false,
  });
  final PolarSdkController polar;
  final CaptureTelemetry telemetry;
  final List<Wearable> wearables;
  final bool recording, busy, demo, beltEnabled;
  final bool usesEarableSdStorage;
  final bool recordPhoneAudio;
  final String? audioInputLabel;
  final bool audioInputSelectionPending;
  final String? beltStatus;
  final ValueChanged<bool> onDemoChanged;
  @override
  State<ResearchDashboard> createState() => _ResearchDashboardState();
}

class _ResearchDashboardState extends State<ResearchDashboard> {
  final Map<String, DevicePosition?> _sides = {};
  Timer? _refresh;

  @override
  void initState() {
    super.initState();
    _resolveSides();
    _refresh = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && widget.recording) {
        setState(() {});
      }
    });
  }

  @override
  void didUpdateWidget(covariant ResearchDashboard oldWidget) {
    super.didUpdateWidget(oldWidget);
    _resolveSides();
  }

  void _resolveSides() {
    for (final device in widget.wearables) {
      final stereo = device.getCapability<StereoDevice>();
      if (stereo == null || _sides.containsKey(device.deviceId)) continue;
      _sides[device.deviceId] = null;
      stereo.position.timeout(const Duration(seconds: 2)).then((value) {
        if (mounted) setState(() => _sides[device.deviceId] = value);
      }).catchError((Object _) {});
    }
  }

  @override
  void dispose() {
    _refresh?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([widget.polar, widget.telemetry]),
      builder: (context, _) {
        final colors = Theme.of(context).colorScheme;
        final locked = widget.recording || widget.busy;
        final ears = widget.wearables
            .where((w) => w.hasCapability<StereoDevice>())
            .toList();
        final observed = widget.telemetry.streams.values.toList();
        final error = widget.telemetry.error;
        final timing = widget.telemetry.synchronization;
        final stale = timing.stale(widget.telemetry.nowUs);
        Widget deviceRow(String title, String detail, IconData icon) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ExcludeSemantics(
                    child: Icon(icon, size: 24, color: colors.primary),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                        const SizedBox(height: 3),
                        Text(detail),
                      ],
                    ),
                  ),
                ],
              ),
            );
        String received(String device) {
          final streams = observed.where((s) => s.device == device).toList();
          if (streams.isEmpty) {
            if (widget.usesEarableSdStorage) {
              return context.tr('Storage: earbud SD · no BLE preview samples');
            }
            return context.tr(
              widget.recording
                  ? 'Connected · awaiting samples'
                  : 'Connected · ready to configure',
            );
          }
          final latest = streams.map((s) => s.lastReceivedUs).reduce(math.max);
          final age = (widget.telemetry.nowUs - latest) / 1000000;
          final state = context.tr(
            !widget.recording
                ? 'Last session'
                : age > 3
                    ? 'No recent data'
                    : 'Receiving',
          );
          final mic = streams.where((s) => s.sensor == 'MICROPHONE');
          final micStatus = context.tr(
            mic.isEmpty
                ? 'Microphone: no data'
                : widget.telemetry.nowUs - mic.first.lastReceivedUs > 3000000
                    ? 'Microphone: stale'
                    : 'Microphone: receiving',
          );
          if (widget.usesEarableSdStorage) {
            return context.trFormat(
              'Storage: earbud SD · BLE preview: {state}',
              {'state': state},
            );
          }
          final sampleCount = streams.map((s) => s.count).fold(0, (a, b) => a + b);
          return '${context.trFormat('{state} · {count} samples', {'state': state, 'count': sampleCount})}\n$micStatus';
        }

        return Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      context.tr('Research capture'),
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    Chip(
                      avatar: Icon(
                        widget.demo ? Icons.science_outlined : Icons.sensors,
                        size: 18,
                      ),
                      label: Text(
                        context.tr(
                          widget.demo ? 'DEMO · SYNTHETIC' : 'DEVICE INPUT',
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  context.tr(
                    widget.demo
                        ? 'Generated test signals only. Exports are marked synthetic_demo.'
                        : 'Record connected devices in one session. Manage connections in Devices.',
                  ),
                ),
                if (!widget.demo && widget.usesEarableSdStorage) ...[
                  const SizedBox(height: 6),
                  Text(
                    context.tr(
                      widget.recordPhoneAudio
                          ? 'Storage: OpenEarable on SD; ElasTech, Polar H10, and Audio on phone.'
                          : 'Storage: OpenEarable on SD; ElasTech and Polar H10 on phone.',
                    ),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
                if (widget.demo) ...[
                  const SizedBox(height: 16),
                  ElasTechMonitor(telemetry: widget.telemetry),
                  const SizedBox(height: 16),
                  deviceRow(
                    context.tr('Left + right OpenEarable'),
                    context.tr(
                      'Synthetic preview · not a wireless throughput test',
                    ),
                    Icons.headphones_outlined,
                  ),
                  deviceRow(
                    context.tr('ElasTech + Polar H10'),
                    context.tr(
                      'Synthetic fixture · no physical measurements saved',
                    ),
                    Icons.science_outlined,
                  ),
                ] else ...[
                  if (ears.isEmpty)
                    deviceRow(
                      context.tr('OpenEarable · left / right'),
                      context.tr('Not connected · connect both ears in Devices'),
                      Icons.headphones_outlined,
                    ),
                  for (final ear in ears)
                    deviceRow(
                      context.trFormat(
                        'OpenEarable · {side}',
                        {
                          'side': context.tr(
                            _sides[ear.deviceId]?.name ?? 'side unknown',
                          ),
                        },
                      ),
                      '${ear.deviceId}\n${received(ear.deviceId)}',
                      Icons.headphones_outlined,
                    ),
                  if (ears.length == 1)
                    Text(context.tr('Second ear not connected.')),
                  deviceRow(
                    'ElasTech',
                    widget.beltStatus != null
                        ? context.tr(widget.beltStatus!)
                        : context.tr(
                            widget.beltEnabled ? 'Connected' : 'Not connected',
                          ),
                    Icons.air,
                  ),
                  deviceRow(
                    'Polar H10',
                    widget.polar.reconnecting
                        ? context.tr('Reconnecting…')
                        : widget.polar.connecting
                            ? context.tr('Connecting…')
                            : widget.polar.connected
                                ? context.trFormat(
                                    'Connected · {id}',
                                    {'id': widget.polar.deviceId ?? ''},
                                  )
                                : context.tr('Not connected'),
                    Icons.monitor_heart_outlined,
                  ),
                  deviceRow(
                    context.tr('External / Phone Audio'),
                    widget.recordPhoneAudio
                        ? context.trFormat(
                            'Enabled · {label} (48 kHz WAV)',
                            {
                              'label': context.tr(
                                widget.audioInputLabel ?? 'System Default',
                              ),
                            },
                          )
                        : widget.audioInputSelectionPending &&
                                widget.audioInputLabel != null
                            ? context.trFormat(
                                'Selected · {label} (tap Apply in Configure)',
                                {
                                  'label': context.tr(widget.audioInputLabel!),
                                },
                              )
                            : context.tr(
                                'Off · configure in Sensors → Configure',
                              ),
                    Icons.mic_none_outlined,
                  ),
                ],
                const Divider(),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: Text(context.tr('Demo replay')),
                  subtitle: Text(
                    context.tr(
                      'Test the dashboard and export without hardware.',
                    ),
                  ),
                  value: widget.demo,
                  onChanged: locked ? null : widget.onDemoChanged,
                ),
                if (error != null)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: colors.errorContainer,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      error,
                      style: TextStyle(color: colors.onErrorContainer),
                    ),
                  ),
                if (widget.recording && timing.expected.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      timing.waiting.isNotEmpty
                          ? context.trFormat(
                              'Waiting for data · {items}',
                              {'items': timing.waiting.join(', ')},
                            )
                          : stale.isNotEmpty
                              ? context.trFormat(
                                  'Data paused · {items}',
                                  {'items': stale.join(', ')},
                                )
                              : context.tr(
                                  widget.usesEarableSdStorage
                                      ? 'Phone inputs receiving'
                                      : 'All requested inputs receiving',
                                ),
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    context.tr(
                      'Shared session timeline · timing validation pending',
                    ),
                  ),
                  for (final warning in timing.warnings.values)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(warning),
                    ),
                ],
                if (observed.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(
                    '${widget.telemetry.demo ? context.tr('SYNTHETIC · ') : ''}'
                    '${context.tr(widget.recording ? 'Received in this session' : 'Last session observations')}',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  for (final stream in observed)
                    _StreamSummary(
                      stream: stream,
                      fresh: widget.recording &&
                          widget.telemetry.nowUs - stream.lastReceivedUs <=
                              3000000,
                    ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

class _StreamSummary extends StatelessWidget {
  const _StreamSummary({required this.stream, required this.fresh});
  final CaptureStreamStats stream;
  final bool fresh;
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${stream.device} · ${stream.sensor}',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          Text(
            context.trFormat(
              '{state} · {count} samples · {rate} received/s',
              {
                'state': context.tr(fresh ? 'Receiving' : 'Stored / stale'),
                'count': stream.count,
                'rate': stream.observedRate.toStringAsFixed(1),
              },
            ),
          ),
        ],
      ),
    );
  }
}
