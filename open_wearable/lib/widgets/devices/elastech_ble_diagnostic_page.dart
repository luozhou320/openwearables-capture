import 'dart:io';

import 'package:flutter/material.dart';
import 'package:open_wearable/models/elastech_ble_diagnostic.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

const elastechBleDiagnosticPath = '/device-detail/elastech-ble-diagnostic';

class ElasTechBleDiagnosticPage extends StatefulWidget {
  const ElasTechBleDiagnosticPage({super.key});

  @override
  State<ElasTechBleDiagnosticPage> createState() =>
      _ElasTechBleDiagnosticPageState();
}

class _ElasTechBleDiagnosticPageState extends State<ElasTechBleDiagnosticPage> {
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
    final controller = context.watch<ElasTechBleDiagnosticController>();
    final locked = context.select<SensorRecorderProvider, bool>(
      (recorder) => recorder.isRecordingLocked,
    );
    return Scaffold(
      appBar: AppBar(title: const Text('ElasTech BLE Diagnostic')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const _DiagnosticNotice(),
          if ((_actionError ?? controller.error) case final error?)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                error,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          const Text(
            'Connects automatically to your ElasTech respiration belt. Power on until the green light stays on, then press M for the blue light.',
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: locked ||
                        _busy ||
                        controller.connected ||
                        controller.connecting
                    ? null
                    : () => _run(controller.connectSmartH),
                icon: const Icon(Icons.bluetooth_searching),
                label: Text(
                  controller.connecting
                      ? 'Finding ElasTech…'
                      : 'Connect ElasTech',
                ),
              ),
              if (controller.connected || controller.connecting)
                OutlinedButton.icon(
                  onPressed: locked || _busy
                      ? null
                      : () => _run(controller.disconnect),
                  icon: const Icon(Icons.link_off),
                  label: Text(controller.connecting ? 'Cancel' : 'Disconnect'),
                ),
            ],
          ),
          if (_busy || controller.connecting)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: LinearProgressIndicator(),
            ),
          const SizedBox(height: 16),
          _CaptureCard(controller: controller),
          const SizedBox(height: 16),
          _LogCard(
            controller: controller,
            busy: _busy,
            run: _run,
          ),
          if (controller.services.isNotEmpty) ...[
            const SizedBox(height: 16),
            _ServicesCard(services: controller.services),
          ],
        ],
      ),
    );
  }
}

class _DiagnosticNotice extends StatelessWidget {
  const _DiagnosticNotice();

  @override
  Widget build(BuildContext context) {
    return Card(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: const Padding(
        padding: EdgeInsets.all(16),
        child: Text(
          'Advanced diagnostics for the shared ElasTech BLE connection. '
          'The five-byte protocol has no device sample timestamp or hardware sequence; '
          'notification indices and host timestamps are recorded on the phone.',
        ),
      ),
    );
  }
}

class _CaptureCard extends StatelessWidget {
  const _CaptureCard({required this.controller});

  final ElasTechBleDiagnosticController controller;

  @override
  Widget build(BuildContext context) {
    final notification = controller.lastNotification;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Notification capture',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text('Connection segment: ${controller.connectionSegment}'),
            Text(
              'FFE1 subscribed: ${controller.notificationReady ? 'yes' : 'no'}',
            ),
            if (controller.mtu case final mtu?) Text('Negotiated MTU: $mtu'),
            Text('Notifications: ${controller.notificationsReceived}'),
            Text('Decoded frames: ${controller.framesReceived}'),
            Text(
              'Malformed notifications: ${controller.malformedNotifications}',
            ),
            if (notification != null) ...[
              const Divider(height: 24),
              Text('Notification #${notification.notificationIndex}'),
              Text('Bytes: ${notification.rawBytes.length}'),
              Text(
                'Frames in notification: ${notification.framesInNotification}',
              ),
              Text('Host monotonic ns: ${notification.hostMonotonicNs}'),
              Text('Host Unix ns: ${notification.hostUnixNs}'),
              const SizedBox(height: 8),
              SelectableText(
                notification.rawBytes
                    .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
                    .join(' '),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      fontFamily: 'RobotoMono',
                    ),
              ),
              for (final frame in notification.frames)
                Text(
                  'stretch=${(frame[1] << 8) | frame[2]} · rate=${frame[3]}',
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _LogCard extends StatelessWidget {
  const _LogCard({
    required this.controller,
    required this.busy,
    required this.run,
  });

  final ElasTechBleDiagnosticController controller;
  final bool busy;
  final Future<void> Function(Future<void> Function()) run;

  @override
  Widget build(BuildContext context) {
    final path = controller.logPath;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Raw JSONL log',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            const Text(
              'Logs scan, GATT, connection and raw notification events independently of formal research recordings.',
            ),
            if (path != null) ...[
              const SizedBox(height: 8),
              SelectableText(
                path,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: busy
                      ? null
                      : () => run(
                            controller.recording
                                ? controller.stopLog
                                : controller.startLog,
                          ),
                  icon: Icon(controller.recording ? Icons.stop : Icons.save),
                  label: Text(controller.recording ? 'Stop log' : 'Start log'),
                ),
                if (path != null && !controller.recording)
                  OutlinedButton.icon(
                    onPressed: busy
                        ? null
                        : () => run(() async {
                              final file = File(path);
                              if (!await file.exists()) {
                                throw StateError(
                                  'The diagnostic log is missing.',
                                );
                              }
                              await SharePlus.instance.share(
                                ShareParams(
                                  files: [
                                    XFile(path, mimeType: 'application/json'),
                                  ],
                                  subject: 'ElasTech BLE diagnostic log',
                                ),
                              );
                            }),
                    icon: const Icon(Icons.share),
                    label: const Text('Share log'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ServicesCard extends StatelessWidget {
  const _ServicesCard({required this.services});

  final List<Map<String, dynamic>> services;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Discovered GATT services',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            for (final service in services)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: SelectableText(service['uuid'] as String),
                children: [
                  for (final characteristic
                      in service['characteristics'] as List? ?? [])
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: SelectableText(characteristic['uuid'] as String),
                      subtitle: Text(
                        'properties=${characteristic['properties']} · '
                        'descriptors=${(characteristic['descriptors'] as List? ?? []).join(', ')}',
                      ),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
