import 'package:flutter/material.dart';
import 'package:open_wearable/l10n/app_l10n.dart';

class NoDevicesPrompt extends StatelessWidget {
  final VoidCallback onScanPressed;
  final String title;
  final String subtitle;

  const NoDevicesPrompt({
    super.key,
    required this.onScanPressed,
    this.title = 'No devices connected',
    this.subtitle = 'Scan for devices to start streaming and recording data.',
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 58,
            height: 58,
            decoration: BoxDecoration(
              color: colorScheme.primaryContainer.withValues(alpha: 0.45),
              shape: BoxShape.circle,
            ),
            alignment: Alignment.center,
            child: Icon(
              Icons.bluetooth_searching_rounded,
              size: 28,
              color: colorScheme.primary,
            ),
          ),
          const SizedBox(height: 14),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 280),
            child: Text(
              context.tr(title),
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          const SizedBox(height: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 280),
            child: Text(
              context.tr(subtitle),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: onScanPressed,
            icon: const Icon(Icons.search_rounded, size: 18),
            label: Text(context.tr('Scan for devices')),
          ),
        ],
      ),
    );
  }
}
