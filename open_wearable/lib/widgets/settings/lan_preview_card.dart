import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:open_wearable/models/lan_preview/lan_preview_controller_facade.dart';
import 'package:open_wearable/models/lan_preview/lan_preview_state.dart';
import 'package:open_wearable/widgets/app_toast.dart';
import 'package:provider/provider.dart';

class LanPreviewCard extends StatefulWidget {
  const LanPreviewCard({super.key});

  @override
  State<LanPreviewCard> createState() => _LanPreviewCardState();
}

class _LanPreviewCardState extends State<LanPreviewCard> {
  bool _busy = false;

  Future<void> _setEnabled(bool value) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await context.read<LanPreviewController>().setEnabled(value);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copyUrl() async {
    final url = context.read<LanPreviewController>().url;
    if (url == null) return;
    await Clipboard.setData(ClipboardData(text: url));
    if (!mounted) return;
    AppToast.show(
      context,
      message: 'Preview link copied.',
      type: AppToastType.success,
      icon: Icons.check_circle_outline_rounded,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!LanPreviewController.supported) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    return Consumer<LanPreviewController>(
      builder: (context, preview, _) {
        final running = preview.state == LanPreviewState.running;
        final starting = preview.state == LanPreviewState.starting;
        final status = switch (preview.state) {
          LanPreviewState.disabled => 'Off',
          LanPreviewState.starting => 'Starting',
          LanPreviewState.running when preview.host == null =>
            'On · Wi-Fi address unavailable',
          LanPreviewState.running =>
            'On · ${preview.clientCount} browser${preview.clientCount == 1 ? '' : 's'}',
          LanPreviewState.error => 'Preview error',
        };
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: colors.primary.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      alignment: Alignment.center,
                      child: Icon(
                        Icons.desktop_windows_rounded,
                        size: 18,
                        color: colors.primary,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Read-only LAN Preview',
                            style: Theme.of(context)
                                .textTheme
                                .titleSmall
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Keep BLE and recording on this phone. View live sensor data in a browser on the same Wi-Fi network.',
                            style: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.copyWith(color: colors.onSurfaceVariant),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Switch.adaptive(
                      value: preview.enabled,
                      onChanged: _busy || starting ? null : _setEnabled,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    status,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: preview.state == LanPreviewState.error
                              ? colors.error
                              : colors.onSurfaceVariant,
                        ),
                  ),
                ),
                if (preview.error != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    preview.error!,
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: colors.error),
                  ),
                ],
                if (running && preview.url != null) ...[
                  const SizedBox(height: 12),
                  InputDecorator(
                    decoration: const InputDecoration(
                      labelText: 'Browser link',
                      helperText:
                          'Open this exact link on the same Wi-Fi network.',
                    ),
                    child: SelectableText(
                      preview.url!,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      FilledButton.tonalIcon(
                        onPressed: _copyUrl,
                        icon: const Icon(Icons.copy_rounded, size: 18),
                        label: const Text('Copy link'),
                      ),
                      TextButton.icon(
                        onPressed: _busy
                            ? null
                            : () async {
                                setState(() => _busy = true);
                                try {
                                  await preview.regenerateToken();
                                } finally {
                                  if (mounted) setState(() => _busy = false);
                                }
                              },
                        icon: const Icon(Icons.key_rounded, size: 18),
                        label: const Text('New access token'),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 8),
                Text(
                  'Read only: no remote connect, configuration, or recording controls. '
                  'No participant identity is sent. Anyone with the link on this network can view the preview.',
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: colors.onSurfaceVariant),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
