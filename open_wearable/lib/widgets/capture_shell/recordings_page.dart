import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_platform_widgets/flutter_platform_widgets.dart';
import 'package:logger/logger.dart';
import 'package:open_wearable/l10n/app_l10n.dart';
import 'package:open_wearable/models/research_participant_registry.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/local_recorder_dialogs.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/local_recorder_empty_state_card.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/local_recorder_file_actions.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/local_recorder_models.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/local_recorder_recording_folder_card.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/local_recorder_storage.dart';
import 'package:provider/provider.dart';

final _logger = Logger();

/// Parses the participant id out of a recording folder name, e.g.
/// `OpenWearables_Recording_P001-V04-R08_2026-12-06T15-37-11.810245`
/// → `P001`. Returns null for unnamed (e.g. demo) recordings.
String? recordingFolderParticipantId(String folderName) {
  final match = RegExp(
    r'^OpenWearables_Recording_(.+)-V\d+-R\d+_\d{4}-\d{2}-\d{2}T',
  ).firstMatch(folderName);
  return match?.group(1);
}

/// Parses the capture date (`yyyy-MM-dd`) out of a recording folder name.
/// Returns null when the name carries no timestamp (very old folders).
String? recordingFolderDate(String folderName) {
  final match =
      RegExp(r'_(\d{4}-\d{2}-\d{2})T\d{2}-\d{2}-\d{2}').firstMatch(folderName);
  return match?.group(1);
}

/// Data tab: every recording folder with share, open and delete actions,
/// filterable by participant and capture date.
class RecordingsPage extends StatefulWidget {
  const RecordingsPage({super.key, this.refreshSignal});

  /// Bumped by the shell whenever the Data tab is selected, so a recording
  /// finished moments ago shows up without a manual pull-to-refresh.
  final ValueListenable<int>? refreshSignal;

  @override
  State<RecordingsPage> createState() => _RecordingsPageState();
}

class _RecordingsPageState extends State<RecordingsPage> {
  static const _all = 'all';
  static const _unassigned = 'none';

  List<LocalRecorderRecordingFolder> _recordings = [];
  final Set<String> _expandedFolders = {};
  String _participantFilter = _all;
  String _dateFilter = _all;

  @override
  void initState() {
    super.initState();
    widget.refreshSignal?.addListener(_onRefreshSignal);
    _refresh();
  }

  @override
  void didUpdateWidget(RecordingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshSignal != widget.refreshSignal) {
      oldWidget.refreshSignal?.removeListener(_onRefreshSignal);
      widget.refreshSignal?.addListener(_onRefreshSignal);
    }
  }

  @override
  void dispose() {
    widget.refreshSignal?.removeListener(_onRefreshSignal);
    super.dispose();
  }

  void _onRefreshSignal() => _refresh();

  Future<void> _refresh() async {
    final recordings = await listRecordingFolders();
    if (!mounted) return;
    setState(() => _recordings = recordings);
  }

  bool _matches(
    LocalRecorderRecordingFolder folder, {
    required String participantFilter,
    required String dateFilter,
  }) {
    final participantId = recordingFolderParticipantId(folder.name);
    if (participantFilter == _unassigned && participantId != null) {
      return false;
    }
    if (participantFilter != _all &&
        participantFilter != _unassigned &&
        participantId != participantFilter) {
      return false;
    }
    if (dateFilter != _all && recordingFolderDate(folder.name) != dateFilter) {
      return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final isRecording = context.select<SensorRecorderProvider, bool>(
      (recorder) => recorder.isRecording,
    );
    final registry = context.select<SensorRecorderProvider,
        ResearchParticipantRegistry>((recorder) => recorder.participants);

    final participantIds = <String>{
      for (final folder in _recordings)
        if (recordingFolderParticipantId(folder.name) case final id?) id,
    }.toList()
      ..sort();
    final hasUnassigned = _recordings.any(
      (folder) => recordingFolderParticipantId(folder.name) == null,
    );
    final dates = <String>{
      for (final folder in _recordings)
        if (recordingFolderDate(folder.name) case final date?) date,
    }.toList()
      ..sort((a, b) => b.compareTo(a));

    // A deleted recording can take its filter value with it; render as
    // "all" until the user picks again (the stored value stays harmless).
    final participantFilter = switch (_participantFilter) {
      _all => _all,
      _unassigned => hasUnassigned ? _unassigned : _all,
      final value => participantIds.contains(value) ? value : _all,
    };
    final dateFilter =
        _dateFilter != _all && !dates.contains(_dateFilter) ? _all : _dateFilter;

    final filtered = _recordings
        .where(
          (folder) => _matches(
            folder,
            participantFilter: participantFilter,
            dateFilter: dateFilter,
          ),
        )
        .toList();
    final filtersActive = participantFilter != _all || dateFilter != _all;

    String participantLabel(String id) {
      for (final profile in registry.profiles) {
        if (profile.id == id) return '$id · ${profile.name}';
      }
      return id;
    }

    Widget filterDropdown({
      required Key key,
      required String label,
      required String value,
      required List<DropdownMenuItem<String>> items,
      required ValueChanged<String> onChanged,
    }) {
      return InputDecorator(
        decoration: InputDecoration(labelText: label, isDense: true),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            key: key,
            value: value,
            isDense: true,
            isExpanded: true,
            items: items,
            onChanged: (selected) {
              if (selected != null) onChanged(selected);
            },
          ),
        ),
      );
    }

    return SafeArea(
      bottom: false,
      child: RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 140),
          children: [
            Text(
              context.tr('Data'),
              style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
            ),
            const SizedBox(height: 16),
            if (_recordings.isNotEmpty) ...[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: filterDropdown(
                      key: const Key('recordings-filter-participant'),
                      label: context.tr('Participant'),
                      value: participantFilter,
                      items: [
                        DropdownMenuItem(
                          value: _all,
                          child: Text(context.tr('All participants')),
                        ),
                        for (final id in participantIds)
                          DropdownMenuItem(
                            value: id,
                            child: Text(
                              participantLabel(id),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        if (hasUnassigned)
                          DropdownMenuItem(
                            value: _unassigned,
                            child: Text(context.tr('No participant linked')),
                          ),
                      ],
                      onChanged: (value) =>
                          setState(() => _participantFilter = value),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: filterDropdown(
                      key: const Key('recordings-filter-date'),
                      label: context.tr('Date'),
                      value: dateFilter,
                      items: [
                        DropdownMenuItem(
                          value: _all,
                          child: Text(context.tr('All dates')),
                        ),
                        for (final date in dates)
                          DropdownMenuItem(value: date, child: Text(date)),
                      ],
                      onChanged: (value) =>
                          setState(() => _dateFilter = value),
                    ),
                  ),
                ],
              ),
              if (filtersActive)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    context.trFormat(
                      '{shown} of {total} recordings',
                      {'shown': filtered.length, 'total': _recordings.length},
                    ),
                    key: const Key('recordings-filter-count'),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                  ),
                ),
              const SizedBox(height: 12),
            ],
            if (_recordings.isEmpty) const LocalRecorderEmptyStateCard(),
            if (_recordings.isNotEmpty && filtered.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 32),
                child: Text(
                  context.tr('No recordings match the filters'),
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                ),
              ),
            for (final folder in filtered)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: LocalRecorderRecordingFolderCard(
                  folder: folder,
                  isCurrentRecording: isRecording,
                  isExpanded: _expandedFolders.contains(folder.path),
                  files: _expandedFolders.contains(folder.path)
                      ? folder.files
                      : const <LocalRecorderRecordingFile>[],
                  updatedLabel: context.trFormat(
                    'Updated {time}',
                    {'time': localRecorderFormatDateTime(folder.updatedAt)},
                  ),
                  onToggleExpanded: () async {
                    final path = folder.path;
                    if (_expandedFolders.contains(path)) {
                      setState(() => _expandedFolders.remove(path));
                      return;
                    }
                    final allFolders = await listRecordingFolders();
                    final fresh = allFolders.firstWhere(
                      (item) => item.path == path,
                      orElse: () => folder,
                    );
                    if (!mounted) return;
                    setState(() {
                      folder.files
                        ..clear()
                        ..addAll(fresh.files);
                      _expandedFolders.add(path);
                    });
                  },
                  onShareFolder: () => _shareFolder(folder),
                  onDeleteFolder: () => _confirmAndDelete(folder),
                  onShareFile: _shareFile,
                  onOpenFile: _openFile,
                  formatFileSize: localRecorderFormatFileSize,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _shareFolder(LocalRecorderRecordingFolder folder) async {
    try {
      await localRecorderShareFolder(folder);
    } catch (error) {
      _logger.e('Error sharing folder: $error');
      if (!mounted) return;
      await LocalRecorderDialogs.showErrorDialog(
        context,
        context.trFormat('Failed to share folder: {error}', {'error': error}),
      );
    }
  }

  Future<void> _shareFile(LocalRecorderRecordingFile file) async {
    try {
      await localRecorderShareFile(file);
    } catch (error) {
      _logger.e('Error sharing file: $error');
      if (!mounted) return;
      await LocalRecorderDialogs.showErrorDialog(
        context,
        context.trFormat('Failed to share file: {error}', {'error': error}),
      );
    }
  }

  Future<void> _openFile(LocalRecorderRecordingFile file) async {
    try {
      await localRecorderOpenRecordingFile(file);
    } catch (_) {
      if (!mounted) return;
      await LocalRecorderDialogs.showErrorDialog(
        context,
        context.tr(
          'Could not open this recording. Use Share file to open it with another app.',
        ),
      );
    }
  }

  Future<void> _confirmAndDelete(LocalRecorderRecordingFolder folder) async {
    final shouldDelete = await showPlatformDialog<bool>(
          context: context,
          builder: (dialogContext) => PlatformAlertDialog(
            title: PlatformText(dialogContext.tr('Delete recording?')),
            content: PlatformText(
              dialogContext.trFormat(
                'This will permanently delete "{name}" and all contained files.',
                {'name': folder.name},
              ),
            ),
            actions: [
              PlatformDialogAction(
                child: PlatformText(dialogContext.tr('Cancel')),
                onPressed: () => Navigator.pop(dialogContext, false),
              ),
              PlatformDialogAction(
                cupertino: (_, __) =>
                    CupertinoDialogActionData(isDestructiveAction: true),
                child: PlatformText(dialogContext.tr('Delete')),
                onPressed: () => Navigator.pop(dialogContext, true),
              ),
            ],
          ),
        ) ??
        false;
    if (!shouldDelete) return;
    try {
      await deleteRecordingFolder(folder.path);
      await _refresh();
    } catch (error) {
      _logger.e('Error deleting recording: $error');
      if (!mounted) return;
      await LocalRecorderDialogs.showErrorDialog(
        context,
        context.trFormat('Failed to delete recording: {error}', {'error': error}),
      );
    }
  }
}
