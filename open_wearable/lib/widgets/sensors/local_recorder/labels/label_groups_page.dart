import 'package:flutter/material.dart';
import 'package:flutter/widget_previews.dart';
import 'package:provider/provider.dart';

import 'package:open_wearable/l10n/app_l10n.dart';
import 'package:open_wearable/view_models/label_group_provider.dart';

import '../../../../models/labels/label.dart';
import '../../../../models/labels/label_group.dart';
import 'label_group_editor_page.dart';

/// A page that lists all label groups and allows managing them.
class LabelGroupsPage extends StatelessWidget {
  const LabelGroupsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<LabelGroupProvider>();
    final groups = provider.labelGroups;
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: Text(context.tr('Label Groups')),
        actions: [
          IconButton(
            tooltip: context.tr('Create'),
            icon: const Icon(Icons.add),
            onPressed: () async {
              await Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => const LabelGroupEditorPage(),
                ),
              );
            },
          ),
        ],
      ),
      body: groups.isEmpty
          ? Center(
              child: Text(
                context.tr('No label groups yet. Tap + to create one.'),
              ),
            )
          : ListView.separated(
              itemCount: groups.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (context, index) {
                final group = groups[index];
                return ListTile(
                  title: Text(group.name),
                  subtitle: Text(
                    context.trFormat(
                      '{count} labels',
                      {'count': group.labels.length},
                    ),
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: context.tr('Edit'),
                        icon: const Icon(Icons.edit_outlined),
                        onPressed: () async {
                          await Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) =>
                                  LabelGroupEditorPage(initialGroup: group),
                            ),
                          );
                        },
                      ),
                      IconButton(
                        tooltip: context.tr('Delete'),
                        icon: Icon(
                          Icons.delete_outline,
                          color: colorScheme.error,
                        ),
                        onPressed: () async {
                          final ok = await showDialog<bool>(
                                context: context,
                                builder: (dialogContext) => AlertDialog(
                                  title: Text(
                                    dialogContext.tr('Delete label group?'),
                                  ),
                                  content: Text(
                                    dialogContext.trFormat(
                                      'Delete "{name}"? This cannot be undone.',
                                      {'name': group.name},
                                    ),
                                  ),
                                  actions: [
                                    TextButton(
                                      onPressed: () =>
                                          Navigator.pop(dialogContext, false),
                                      child: Text(dialogContext.tr('Cancel')),
                                    ),
                                    TextButton(
                                      style: TextButton.styleFrom(
                                        foregroundColor: colorScheme.error,
                                      ),
                                      onPressed: () =>
                                          Navigator.pop(dialogContext, true),
                                      child: Text(dialogContext.tr('Delete')),
                                    ),
                                  ],
                                ),
                              ) ??
                              false;

                          if (!ok) return;
                          if (!context.mounted) return;
                          await context
                              .read<LabelGroupProvider>()
                              .deleteGroup(group);
                        },
                      ),
                    ],
                  ),
                  onTap: () async {
                    await Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) =>
                            LabelGroupEditorPage(initialGroup: group),
                      ),
                    );
                  },
                );
              },
            ),
    );
  }
}

@Preview(name: 'LabelGroupsPage')
Widget labelGroupsPagePreview() {
  final provider = LabelGroupProvider();
  provider.addOrUpdateGroup(
    LabelGroup(
      name: 'Activities',
      labels: [
        Label(name: 'Walking', color: Colors.green),
        Label(name: 'Running', color: Colors.red),
      ],
    ),
  );
  provider.addOrUpdateGroup(
    LabelGroup(
      name: 'Postures',
      labels: [
        Label(name: 'Sitting', color: Colors.blue),
        Label(name: 'Standing', color: Colors.orange),
      ],
    ),
  );
  return ChangeNotifierProvider<LabelGroupProvider>.value(
    value: provider,
    child: const Scaffold(
      body: LabelGroupsPage(),
    ),
  );
}
