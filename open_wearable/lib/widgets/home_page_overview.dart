import 'package:flutter/material.dart';
import 'package:flutter_platform_widgets/flutter_platform_widgets.dart';
import 'package:go_router/go_router.dart';
import 'package:open_earable_flutter/open_earable_flutter.dart';
import 'package:open_wearable/l10n/app_l10n.dart';
import 'package:open_wearable/models/device_name_formatter.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:open_wearable/view_models/wearables_provider.dart';
import 'package:open_wearable/widgets/connector_activity_indicator.dart';
import 'package:open_wearable/widgets/devices/capture_device_pages.dart';
import 'package:open_wearable/widgets/devices/device_detail/device_detail_dialog.dart';
import 'package:open_wearable/widgets/recording_activity_indicator.dart';
import 'package:open_wearable/widgets/sensors/sensor_page_spacing.dart';
import 'package:provider/provider.dart';

const double _overviewDevicePillMinHeight = 30;

class OverviewPage extends StatelessWidget {
  final VoidCallback onDeviceSectionRequested;
  final void Function(int tabIndex) onSensorTabRequested;

  const OverviewPage({
    super.key,
    required this.onDeviceSectionRequested,
    required this.onSensorTabRequested,
  });

  @override
  Widget build(BuildContext context) {
    return PlatformScaffold(
      appBar: PlatformAppBar(
        title: Text(context.tr('Overview')),
        trailingActions: [
          const AppBarRecordingIndicator(),
          const ConnectorActivityIndicator(),
          Tooltip(
            message: context.tr('Manage devices'),
            child: PlatformIconButton(
              icon: Icon(context.platformIcons.bluetooth),
              onPressed: onDeviceSectionRequested,
            ),
          ),
        ],
      ),
      body: Consumer2<WearablesProvider, SensorRecorderProvider>(
        builder: (context, wearablesProvider, recorderProvider, _) {
          final wearables = wearablesProvider.wearables;
          final belt = recorderProvider.elastechBleInput;
          final polar = recorderProvider.polarSdk;
          final beltConnected = belt?.connected == true;
          final polarConnected = polar.connected;
          final connectedCount = wearables.length +
              (beltConnected ? 1 : 0) +
              (polarConnected ? 1 : 0);
          final isRecording = recorderProvider.isRecording;
          final hasRecordableInput = recorderProvider.hasSensorsConnected ||
              (beltConnected && belt!.notificationReady) ||
              polarConnected;
          final recordingStart = recorderProvider.recordingStart;

          return ListView(
            padding: SensorPageSpacing.pagePaddingWithBottomInset(context),
            children: [
              _OverviewHeroCard(
                wearables: wearables,
                connectedCount: connectedCount,
                isRecording: isRecording,
                hasRecordableInput: hasRecordableInput,
                recordingStart: recordingStart,
                elasTechConnected: beltConnected,
                polarConnected: polarConnected,
                onWearableTap: (wearable) =>
                    _openDeviceFromOverview(context, wearable),
                onElasTechTap: () => context.push(elastechDevicePath),
                onPolarTap: () => context.push(polarH10DevicePath),
              ),
              _OverviewWorkflowIntroCard(
                onDevicesRequested: onDeviceSectionRequested,
                onSensorTabRequested: onSensorTabRequested,
              ),
            ],
          );
        },
      ),
    );
  }

  static String formatRecordingTime(
    DateTime? time, [
    BuildContext? context,
  ]) {
    if (time == null) {
      return context?.tr('Recording active') ?? 'Recording active';
    }
    final local = time.toLocal();
    String twoDigits(int n) => n.toString().padLeft(2, '0');
    final formatted = '${twoDigits(local.hour)}:${twoDigits(local.minute)}';
    return context?.trFormat(
          'Recording since {time}',
          {'time': formatted},
        ) ??
        'Recording since $formatted';
  }

  void _openDeviceFromOverview(BuildContext context, Wearable wearable) {
    onDeviceSectionRequested();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!context.mounted) {
        return;
      }

      final isLargeScreen = MediaQuery.of(context).size.width > 600;
      if (isLargeScreen) {
        showDeviceDetailDialog(context, device: wearable);
        return;
      }
      context.push('/device-detail', extra: wearable);
    });
  }
}

class _OverviewWorkflowIntroCard extends StatelessWidget {
  final VoidCallback onDevicesRequested;
  final void Function(int tabIndex) onSensorTabRequested;

  const _OverviewWorkflowIntroCard({
    required this.onDevicesRequested,
    required this.onSensorTabRequested,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.tr('How the OpenWearables App Works'),
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              context.tr(
                'Typical workflow: connect devices, configure sensors, validate signal quality, then record.',
              ),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            _OverviewWorkflowStep(
              icon: Icons.bluetooth_connected,
              title: 'Connect devices',
              detail: 'Connect OpenEarable, ElasTech or Polar H10.',
              sectionLabel: 'Devices',
              isLast: false,
              onTap: onDevicesRequested,
            ),
            _OverviewWorkflowStep(
              icon: Icons.tune_outlined,
              title: 'Configure OpenEarable (optional)',
              detail: 'Set earbud channels and sampling when used.',
              sectionLabel: 'Sensors › Configure',
              isLast: false,
              onTap: () => onSensorTabRequested(0),
            ),
            _OverviewWorkflowStep(
              icon: Icons.ssid_chart_outlined,
              title: 'View sensor data',
              detail: 'Check live signal quality before capture.',
              sectionLabel: 'Sensors › Live Data',
              isLast: false,
              onTap: () => onSensorTabRequested(1),
            ),
            _OverviewWorkflowStep(
              icon: Icons.fiber_smart_record,
              title: 'Record',
              detail: 'Start and monitor recording.',
              sectionLabel: 'Sensors › Recorder',
              isLast: true,
              onTap: () => onSensorTabRequested(2),
            ),
          ],
        ),
      ),
    );
  }
}

class _OverviewWorkflowStep extends StatelessWidget {
  final IconData icon;
  final String title;
  final String detail;
  final String sectionLabel;
  final bool isLast;
  final VoidCallback onTap;

  const _OverviewWorkflowStep({
    required this.icon,
    required this.title,
    required this.detail,
    required this.sectionLabel,
    required this.isLast,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final markerFill = colorScheme.surfaceContainerHighest;
    final markerBorder = colorScheme.outlineVariant.withValues(alpha: 0.7);
    final timelineColor = colorScheme.outlineVariant.withValues(alpha: 0.65);

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: 28,
              child: Column(
                children: [
                  Container(
                    height: 24,
                    width: 24,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: markerFill,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: markerBorder),
                    ),
                    child: Icon(
                      icon,
                      size: 14,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                  if (!isLast)
                    Expanded(
                      child: Container(
                        width: 2,
                        margin: const EdgeInsets.only(top: 6),
                        decoration: BoxDecoration(
                          color: timelineColor,
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: onTap,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 8,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              context.tr(title),
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              context.tr(detail),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              context.tr(sectionLabel),
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: colorScheme.primary,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        margin: const EdgeInsets.only(left: 8),
                        height: 30,
                        width: 30,
                        decoration: BoxDecoration(
                          color: colorScheme.primary.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Icon(
                          Icons.arrow_forward_rounded,
                          size: 18,
                          color: colorScheme.primary.withValues(alpha: 0.9),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _OverviewHeroCard extends StatelessWidget {
  final List<Wearable> wearables;
  final int connectedCount;
  final bool isRecording;
  final bool hasRecordableInput;
  final DateTime? recordingStart;
  final bool elasTechConnected;
  final bool polarConnected;
  final void Function(Wearable wearable) onWearableTap;
  final VoidCallback onElasTechTap;
  final VoidCallback onPolarTap;

  const _OverviewHeroCard({
    required this.wearables,
    required this.connectedCount,
    required this.isRecording,
    required this.hasRecordableInput,
    required this.recordingStart,
    required this.elasTechConnected,
    required this.polarConnected,
    required this.onWearableTap,
    required this.onElasTechTap,
    required this.onPolarTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isReady = connectedCount > 0 && hasRecordableInput && !isRecording;

    final statusLabel = isRecording
        ? 'RECORDING'
        : isReady
            ? 'READY'
            : connectedCount == 0
                ? 'DISCONNECTED'
                : 'SETUP';
    final statusColor = isRecording
        ? colorScheme.error
        : isReady
            ? const Color(0xFF2E7D32)
            : colorScheme.onSurfaceVariant.withValues(alpha: 0.95);
    final statusBackground = statusColor.withValues(alpha: 0.15);
    final statusBorder = statusColor.withValues(alpha: 0.35);

    final title = isRecording
        ? 'Recording in progress'
        : isReady
            ? 'Ready for capture'
            : connectedCount == 0
                ? 'No devices connected'
                : 'Setup required';
    final subtitle = isRecording
        ? OverviewPage.formatRecordingTime(recordingStart, context)
        : isReady
            ? 'Check live data, then start recording.'
            : connectedCount > 0
                ? 'Finish device setup before recording.'
                : 'Connect a device in Devices to begin.';

    final devicePills = <Widget>[
      for (final wearable in wearables)
        _ConnectedWearablePill.device(
          wearable: wearable,
          onWearableTap: onWearableTap,
        ),
      if (elasTechConnected)
        _ConnectedDevicePill(
          label: 'ElasTech',
          icon: Icons.air,
          onTap: onElasTechTap,
        ),
      if (polarConnected)
        _ConnectedDevicePill(
          label: 'Polar H10',
          icon: Icons.monitor_heart_outlined,
          onTap: onPolarTap,
        ),
    ];
    final visibleDevicePills = devicePills.take(5).toList(growable: false);
    final hiddenDeviceCount = devicePills.length - visibleDevicePills.length;

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    context.tr(title),
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: statusBackground,
                    border: Border.all(color: statusBorder),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    context.tr(statusLabel),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: statusColor,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.4,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              context.tr(subtitle),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                if (isRecording)
                  const RecordingActivityIndicator(
                    size: 8,
                    showIdleOutline: false,
                    padding: EdgeInsets.zero,
                  )
                else
                  Container(
                    height: 8,
                    width: 8,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: statusColor,
                    ),
                  ),
                const SizedBox(width: 8),
                Text(
                  context.trFormat(
                    'Connected Devices ({count})',
                    {'count': connectedCount},
                  ),
                  style: theme.textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (connectedCount == 0)
              Text(
                context.tr('No devices connected.'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              )
            else
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  ...visibleDevicePills,
                  if (hiddenDeviceCount > 0)
                    _ConnectedWearablePill.summary(
                      summaryLabel: context.trFormat(
                        '+{count} more',
                        {'count': hiddenDeviceCount},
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

class _ConnectedWearablePill extends StatefulWidget {
  final Wearable? wearable;
  final String? summaryLabel;
  final void Function(Wearable wearable)? onWearableTap;

  const _ConnectedWearablePill.device({
    required this.wearable,
    required this.onWearableTap,
  }) : summaryLabel = null;

  const _ConnectedWearablePill.summary({
    required this.summaryLabel,
  })  : wearable = null,
        onWearableTap = null;

  String get label {
    final name = wearable?.name;
    if (name != null) {
      return formatWearableDisplayName(name);
    }
    return summaryLabel ?? '';
  }

  @override
  State<_ConnectedWearablePill> createState() => _ConnectedWearablePillState();
}

class _ConnectedWearablePillState extends State<_ConnectedWearablePill> {
  Future<DevicePosition?>? _positionFuture;

  @override
  void initState() {
    super.initState();
    _positionFuture = _buildPositionFuture(widget.wearable);
  }

  @override
  void didUpdateWidget(covariant _ConnectedWearablePill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.wearable != widget.wearable) {
      _positionFuture = _buildPositionFuture(widget.wearable);
    }
  }

  Future<DevicePosition?>? _buildPositionFuture(Wearable? wearable) {
    if (wearable == null || !wearable.hasCapability<StereoDevice>()) {
      return null;
    }
    return wearable.requireCapability<StereoDevice>().position;
  }

  @override
  Widget build(BuildContext context) {
    Widget buildPill(String? sideLabel) {
      final wearable = widget.wearable;
      return _ConnectedDevicePill(
        label: widget.label,
        sideLabel: sideLabel,
        onTap: wearable != null && widget.onWearableTap != null
            ? () => widget.onWearableTap!(wearable)
            : null,
      );
    }

    if (_positionFuture == null) {
      return buildPill(null);
    }

    return FutureBuilder<DevicePosition?>(
      future: _positionFuture,
      builder: (context, snapshot) {
        final sideLabel = switch (snapshot.data) {
          DevicePosition.left => 'L',
          DevicePosition.right => 'R',
          _ => null,
        };
        return buildPill(sideLabel);
      },
    );
  }
}

class _ConnectedDevicePill extends StatelessWidget {
  const _ConnectedDevicePill({
    required this.label,
    this.icon,
    this.sideLabel,
    this.onTap,
  });

  final String label;
  final IconData? icon;
  final String? sideLabel;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final pill = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: colorScheme.outlineVariant.withValues(alpha: 0.6),
        ),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minHeight: _overviewDevicePillMinHeight,
        ),
        child: Align(
          alignment: Alignment.center,
          widthFactor: 1,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                ExcludeSemantics(
                  child: Icon(icon, size: 16, color: colorScheme.primary),
                ),
                const SizedBox(width: 5),
              ],
              Text(
                label,
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
              ),
              if (sideLabel != null) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: colorScheme.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: colorScheme.primary.withValues(alpha: 0.24),
                    ),
                  ),
                  child: Text(
                    sideLabel!,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: colorScheme.primary,
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );

    if (onTap == null) return pill;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: pill,
      ),
    );
  }
}
