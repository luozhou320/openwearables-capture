import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_platform_widgets/flutter_platform_widgets.dart';
import 'package:open_earable_flutter/open_earable_flutter.dart';
import 'package:open_wearable/l10n/app_l10n.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:provider/provider.dart';

/// Row that shows the current file prefix of an [EdgeRecorderManager]
/// and lets the user change it.
class EdgeRecorderPrefixRow extends StatefulWidget {
  const EdgeRecorderPrefixRow({
    super.key,
    required this.manager,
    this.pairedManager,
  });

  final EdgeRecorderManager manager;
  final EdgeRecorderManager? pairedManager;

  @override
  State<EdgeRecorderPrefixRow> createState() => _RecorderPrefixRowState();
}

class _RecorderPrefixRowState extends State<EdgeRecorderPrefixRow> {
  late Future<String> _prefixFuture;
  late final TextEditingController _editPrefixController;

  @override
  void initState() {
    super.initState();
    _editPrefixController = TextEditingController();
    _loadPrefix();
  }

  @override
  void dispose() {
    _editPrefixController.dispose();
    super.dispose();
  }

  void _loadPrefix() {
    _prefixFuture = widget.manager.filePrefix;
  }

  bool get _captureLocked =>
      context.read<SensorRecorderProvider?>()?.isRecordingLocked ?? false;

  Future<void> _showEditDialog(String current) async {
    if (_captureLocked) return;
    _editPrefixController.value = TextEditingValue(
      text: current,
      selection: TextSelection.collapsed(offset: current.length),
    );
    final result = await showPlatformDialog<bool>(
      context: context,
      builder: (dialogContext) => PlatformAlertDialog(
        title: PlatformText(dialogContext.tr('Set Recording Prefix')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              dialogContext.tr(
                'This prefix is placed before the current time on the device when recordings are created.',
              ),
              style: Theme.of(dialogContext).textTheme.bodySmall?.copyWith(
                    color: Theme.of(dialogContext).colorScheme.onSurfaceVariant,
                  ),
            ),
            const SizedBox(height: 10),
            Text(
              dialogContext.tr('Format: <prefix> + <device-time>'),
              style: Theme.of(dialogContext).textTheme.bodySmall,
            ),
            const SizedBox(height: 10),
            PlatformTextField(
              controller: _editPrefixController,
              autofocus: true,
              material: (_, __) => MaterialTextFieldData(
                decoration: InputDecoration(
                  hintText: dialogContext.tr('Prefix'),
                ),
              ),
            ),
          ],
        ),
        actions: <Widget>[
          PlatformDialogAction(
            child: PlatformText(dialogContext.tr('Cancel')),
            onPressed: () => Navigator.pop(dialogContext, false),
          ),
          PlatformDialogAction(
            child: PlatformText(dialogContext.tr('Save')),
            onPressed: () => Navigator.pop(dialogContext, true),
          ),
        ],
      ),
    );

    if (!mounted) return;
    if (result == true) {
      if (_captureLocked) {
        await _showError(
          context.tr('Stop recording before changing the filename prefix.'),
        );
        return;
      }
      final prefix = _editPrefixController.text.trim();
      if (prefix.isEmpty || prefix.length > 63) {
        await _showError(
          context.tr('Enter a prefix between 1 and 63 characters.'),
        );
        return;
      }
      // The device API writes character codes directly, not UTF-8.
      if (RegExp(r'[^\x20-\x7e]|[<>:"/\\|?*]').hasMatch(prefix)) {
        await _showError(
          context.tr('Use ASCII characters without <>:"/\\|?*.'),
        );
        return;
      }
      final failures = <String>[];
      Future<void> write(EdgeRecorderManager manager, String label) async {
        try {
          await manager.setFilePrefix(prefix);
        } catch (_) {
          failures.add(label);
        }
      }

      await Future.wait([
        write(
          widget.manager,
          widget.pairedManager == null ? 'device' : 'first device',
        ),
        if (widget.pairedManager != null)
          write(widget.pairedManager!, 'paired device'),
      ]);
      if (!mounted) {
        return;
      }
      setState(_loadPrefix);
      if (failures.isNotEmpty) {
        final localizedTargets =
            failures.map((item) => context.tr(item)).join(context.tr(' and '));
        await _showError(
          context.trFormat(
            'Could not update {targets}. Check the connection and try again.',
            {'targets': localizedTargets},
          ),
        );
      }
    }
  }

  Future<void> _showError(String message) => showPlatformDialog<void>(
        context: context,
        builder: (dialogContext) => PlatformAlertDialog(
          title: PlatformText(dialogContext.tr('Prefix not saved')),
          content: Text(message),
          actions: [
            PlatformDialogAction(
              child: PlatformText(dialogContext.tr('OK')),
              onPressed: () => Navigator.pop(dialogContext),
            ),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final captureLocked =
        context.watch<SensorRecorderProvider?>()?.isRecordingLocked ?? false;
    return FutureBuilder<String>(
      future: _prefixFuture,
      builder: (context, snapshot) {
        final isDone = snapshot.connectionState == ConnectionState.done;
        final rawPrefix = snapshot.data ?? '';
        final prefix = rawPrefix.trim();
        final hasPrefix = prefix.isNotEmpty;

        return PlatformListTile(
          title: PlatformText(context.tr('On-Device Filename Prefix')),
          subtitle: Text(
            captureLocked
                ? context.tr('Filename prefix is locked while recording.')
                : hasPrefix
                    ? context.trFormat(
                        'Used as: "{prefix}" + <device-time>',
                        {'prefix': prefix},
                      )
                    : context.tr('Used as: <prefix> + <device-time>'),
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
          ),
          trailing: isDone
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    PlatformText(hasPrefix ? prefix : context.tr('(empty)')),
                    const SizedBox(width: 8),
                    GestureDetector(
                      onTap:
                          captureLocked ? null : () => _showEditDialog(prefix),
                      child: Icon(
                        captureLocked
                            ? Icons.lock_outline
                            : isCupertino(context)
                                ? CupertinoIcons.pencil
                                : Icons.edit,
                        size: 18,
                      ),
                    ),
                  ],
                )
              : const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
          onTap:
              isDone && !captureLocked ? () => _showEditDialog(prefix) : null,
        );
      },
    );
  }
}
