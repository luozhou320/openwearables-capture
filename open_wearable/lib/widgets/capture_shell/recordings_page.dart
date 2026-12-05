import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_platform_widgets/flutter_platform_widgets.dart';
import 'package:logger/logger.dart';
import 'package:open_wearable/l10n/app_l10n.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/local_recorder_dialogs.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/local_recorder_empty_state_card.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/local_recorder_file_actions.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/local_recorder_models.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/local_recorder_recording_folder_card.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/local_recorder_storage.dart';
import 'package:provider/provider.dart';

final _logger = Logger();

/// Data tab: every recording folder with share, open and delete actions.
class RecordingsPage extends StatefulWidget {
  const RecordingsPage({super.key, this.refreshSignal});

  /// Bumped by the shell whenever the Data tab is selected, so a recording
  /// finished moments ago shows up without a manual pull-to-refresh.
  final ValueListenable<int>? refreshSignal;

  @override
  State<RecordingsPage> createState() => _RecordingsPageState();
}

class _RecordingsPageState extends State<RecordingsPage> {
  List<LocalRecorderRecordingFolder> _recordings = [];
  final Set<String> _expandedFolders = {};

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

  @override
  Widget build(BuildContext context) {
    final isRecording = context.select<SensorRecorderProvider, bool>(
      (recorder) => recorder.isRecording,
    );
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
            if (_recordings.isEmpty) const LocalRecorderEmptyStateCard(),
            for (final folder in _recordings)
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
