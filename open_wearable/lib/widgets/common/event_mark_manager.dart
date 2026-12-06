import 'package:flutter/material.dart';
import 'package:open_wearable/l10n/app_l10n.dart';
import 'package:open_wearable/view_models/event_mark_provider.dart';
import 'package:provider/provider.dart';

/// Icon for a cockpit event mark: built-ins keep their clinical icons,
/// custom marks get a generic tag.
IconData eventMarkIcon(EventMark mark) {
  const builtinIcons = <String, IconData>{
    'exercise_start': Icons.directions_run_rounded,
    'exercise_end': Icons.airline_seat_recline_normal_rounded,
    'auscultation': Icons.hearing_rounded,
    'cough': Icons.sick_outlined,
    'wheeze': Icons.air_rounded,
    'dyspnea': Icons.monitor_heart_outlined,
    'device_adjust': Icons.build_circle_outlined,
  };
  return builtinIcons[mark.id] ?? Icons.label_outline_rounded;
}

/// Opens the event-mark manager as a modal bottom sheet. Available both from
/// the recording cockpit and from Settings (no recording required).
Future<void> showEventMarkManager(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) => Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(sheetContext).viewInsets.bottom,
      ),
      child: const EventMarkManagerSheet(),
    ),
  );
}

/// Maintains the cockpit event marks: drag to reorder, delete any mark, add
/// custom ones, or restore the study defaults. Changes persist immediately.
class EventMarkManagerSheet extends StatefulWidget {
  const EventMarkManagerSheet({super.key});

  @override
  State<EventMarkManagerSheet> createState() => _EventMarkManagerSheetState();
}

class _EventMarkManagerSheetState extends State<EventMarkManagerSheet> {
  final TextEditingController _nameController = TextEditingController();
  bool _showNameError = false;

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  void _add() {
    final added = context.read<EventMarkProvider>().addMark(_nameController.text);
    setState(() => _showNameError = added == null);
    if (added != null) _nameController.clear();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final marks = context.watch<EventMarkProvider>().marks;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              context.tr('Manage marks'),
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            // Flexible (not a fixed fraction alone) so the list shrinks when
            // the keyboard pushes the sheet up instead of overflowing.
            Flexible(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(context).size.height * 0.35,
                ),
                child: ReorderableListView.builder(
                  shrinkWrap: true,
                  buildDefaultDragHandles: false,
                  itemCount: marks.length,
                  onReorderItem: context.read<EventMarkProvider>().reorder,
                  itemBuilder: (context, index) {
                    final mark = marks[index];
                    return ListTile(
                      key: Key('event-mark-row-${mark.id}'),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(eventMarkIcon(mark)),
                      title: Text(
                        mark.builtin ? context.tr(mark.label) : mark.label,
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            key: Key('event-mark-delete-${mark.id}'),
                            tooltip: context.trFormat(
                              'Delete mark {label}',
                              {
                                'label': mark.builtin
                                    ? context.tr(mark.label)
                                    : mark.label,
                              },
                            ),
                            icon: const Icon(Icons.delete_outline_rounded),
                            onPressed: () => context
                                .read<EventMarkProvider>()
                                .removeMark(mark.id),
                          ),
                          ReorderableDragStartListener(
                            index: index,
                            child: Padding(
                              padding: const EdgeInsets.only(left: 4),
                              child: Icon(
                                Icons.drag_indicator_rounded,
                                key: Key('event-mark-drag-${mark.id}'),
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('event-mark-name-field'),
                    controller: _nameController,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => _add(),
                    decoration: InputDecoration(
                      isDense: true,
                      labelText: context.tr('Mark name'),
                      errorText: _showNameError
                          ? context.tr('Name is empty or already used')
                          : null,
                    ),
                    onChanged: (_) {
                      if (_showNameError) setState(() => _showNameError = false);
                    },
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  key: const Key('event-mark-add'),
                  onPressed: _add,
                  icon: const Icon(Icons.add_rounded),
                  label: Text(context.tr('Add')),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                key: const Key('event-marks-restore-defaults'),
                onPressed: () =>
                    context.read<EventMarkProvider>().restoreDefaults(),
                icon: const Icon(Icons.restart_alt_rounded, size: 18),
                label: Text(context.tr('Restore defaults')),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
