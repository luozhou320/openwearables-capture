import 'package:flutter/material.dart';
import 'package:open_wearable/l10n/app_l10n.dart';
import 'package:open_wearable/theme/app_theme.dart';

/// Shared connection-state vocabulary for the three BLE device cards
/// (OpenEarable, ElasTech, Polar H10). Amber covers every in-flight state
/// (connecting, scanning, reconnecting, preparing, partially connected).
enum ConnectionStatus { notConnected, connecting, connected }

/// Status pill with the shared colour semantics: grey = not connected,
/// amber = in flight, green = connected.
class ConnectionStatusPill extends StatelessWidget {
  const ConnectionStatusPill({super.key, required this.status, this.label});

  final ConnectionStatus status;

  /// Optional override (e.g. 'Scanning…' or '1/2'); defaults to the
  /// vocabulary for [status].
  final String? label;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final color = switch (status) {
      ConnectionStatus.connected => AppTheme.instrumentReady,
      ConnectionStatus.connecting => AppTheme.instrumentWarning,
      ConnectionStatus.notConnected => colors.onSurfaceVariant,
    };
    final text = label ??
        switch (status) {
          ConnectionStatus.connected => 'Connected',
          ConnectionStatus.connecting => 'Connecting…',
          ConnectionStatus.notConnected => 'Not connected',
        };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Text(
        context.tr(text),
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: color,
              fontWeight: FontWeight.w700,
            ),
      ),
    );
  }
}

/// The unified connect/cancel/disconnect action row. All three device cards
/// use it so the connect operation feels identical everywhere:
/// disconnected → [Connect {device}], in flight → [Connecting… + Cancel],
/// connected → [Disconnect {device}].
class ConnectionActions extends StatelessWidget {
  const ConnectionActions({
    super.key,
    required this.deviceName,
    required this.connected,
    required this.connecting,
    required this.disabled,
    required this.onConnect,
    required this.onDisconnect,
    this.onCancel,
  });

  final String deviceName;
  final bool connected;
  final bool connecting;
  final bool disabled;
  final VoidCallback onConnect;
  final VoidCallback onDisconnect;

  /// What Cancel does while [connecting]. Defaults to [onDisconnect]; the
  /// OpenEarable card overrides it to stop scanning without disconnecting
  /// already-connected earbuds.
  final VoidCallback? onCancel;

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
            onPressed: disabled ? null : (onCancel ?? onDisconnect),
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

/// Unified skeleton for the three BLE device connection cards on
/// /connect-devices: header with icon, name, status pill and an optional
/// count badge, a body slot for device-specific rows, and an optional
/// details entry at the bottom.
class DeviceConnectionCard extends StatelessWidget {
  const DeviceConnectionCard({
    super.key,
    required this.icon,
    required this.title,
    required this.status,
    this.statusLabel,
    this.countBadge,
    this.detailsLabel,
    this.onDetailsTap,
    required this.children,
  });

  final IconData icon;
  final String title;
  final ConnectionStatus status;

  /// Passed through to [ConnectionStatusPill.label].
  final String? statusLabel;

  /// Optional count badge such as '2/2' for the earbud pair.
  final String? countBadge;

  /// Optional details row (e.g. sensor settings or live preview page).
  final String? detailsLabel;
  final VoidCallback? onDetailsTap;

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 20, color: colors.onSurfaceVariant),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    context.tr(title),
                    style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                  ),
                ),
                if (countBadge != null) ...[
                  Text(
                    countBadge!,
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                          color: colors.onSurfaceVariant,
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                  const SizedBox(width: 8),
                ],
                ConnectionStatusPill(status: status, label: statusLabel),
              ],
            ),
            for (final child in children)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: child,
              ),
            if (detailsLabel != null && onDetailsTap != null) ...[
              const SizedBox(height: 8),
              Divider(
                height: 1,
                thickness: 0.6,
                color: colors.outlineVariant.withValues(alpha: 0.55),
              ),
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: onDetailsTap,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          context.tr(detailsLabel!),
                          style:
                              Theme.of(context).textTheme.labelLarge?.copyWith(
                                    color: colors.primary,
                                    fontWeight: FontWeight.w600,
                                  ),
                        ),
                      ),
                      Icon(
                        Icons.chevron_right,
                        size: 18,
                        color: colors.primary,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Red inline error text shown when a connection action fails.
class DeviceConnectionError extends StatelessWidget {
  const DeviceConnectionError({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) => Text(
        context.tr(message),
        style: TextStyle(color: Theme.of(context).colorScheme.error),
      );
}
