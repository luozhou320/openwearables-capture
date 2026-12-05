import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_platform_widgets/flutter_platform_widgets.dart';
import 'package:go_router/go_router.dart';
import 'package:logger/logger.dart';
import 'package:open_wearable/l10n/app_l10n.dart';
import 'package:open_wearable/models/labels/label_group.dart';
import 'package:open_wearable/models/required_capture_inputs.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/local_recorder_dialogs.dart';
import 'package:provider/provider.dart';
import 'package:open_wearable/view_models/label_group_provider.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:open_wearable/view_models/wearables_provider.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/labels/active_label_bar.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/labels/label_group_selector.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/local_recorder_empty_state_card.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/local_recorder_file_actions.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/local_recorder_files.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/local_recorder_models.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/local_recorder_recording_card.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/local_recorder_recording_folder_card.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/local_recorder_see_all_recordings_card.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/local_recorder_storage.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/recording_session_screen.dart';
import 'package:open_wearable/widgets/sensors/sensor_page_spacing.dart';
import '../../settings/research_participant_dialog.dart';
import 'research_dashboard.dart';

Logger _logger = Logger();

// MARK: - LocalRecorderView

class LocalRecorderView extends StatefulWidget {
  const LocalRecorderView({super.key});

  @override
  State<LocalRecorderView> createState() => _LocalRecorderViewState();
}

class _LocalRecorderViewState extends State<LocalRecorderView> {
  static const int _startCountdownTotalSeconds = 3;

  List<LocalRecorderRecordingFolder> _recordings = [];
  final Set<String> _expandedFolders = {}; // Track which folders are expanded
  Timer? _recordingTimer;
  Duration _elapsedRecording = Duration.zero;
  bool _lastRecordingState = false;
  bool _isStartingRecording = false;
  bool _isCountdownOpen = false;
  bool _replayDemo = false;
  bool _isHandlingStopAction = false;
  bool _turnOffSensorsWhenStopping = false;
  DateTime? _activeRecordingStart;
  SensorRecorderProvider? _recorder;

  @override
  void initState() {
    super.initState();
    _listRecordings();
  }

  /// Helper to show cross-platform error dialogs instead of SnackBars
  Future<void> _showErrorDialog(String message) async {
    if (!mounted) return;
    await showPlatformDialog(
      context: context,
      builder: (dialogContext) => PlatformAlertDialog(
        title: PlatformText(dialogContext.tr('Error')),
        content: PlatformText(message),
        actions: [
          PlatformDialogAction(
            child: PlatformText(dialogContext.tr('OK')),
            onPressed: () => Navigator.pop(dialogContext),
          ),
        ],
      ),
    );
  }

  /// Load the list of recording folders from the device's storage, filtering and sorting them appropriately.
  Future<void> _listRecordings() async {
    final recordings = await listRecordingFolders();
    if (!mounted) return;
    setState(() {
      _recordings = recordings;
    });
  }

  List<LocalRecorderRecordingFile> _getFilesInFolder(
    LocalRecorderRecordingFolder folder,
  ) {
    return folder.files;
  }

  /// Show a confirmation dialog before deleting a recording folder or file, and handle the deletion if confirmed.
  Future<bool> _confirmAndDeleteRecording(
    LocalRecorderRecordingFolder entity,
  ) async {
    if (!mounted) return false;
    final name = entity.name;
    final shouldDelete = await showPlatformDialog<bool>(
          context: context,
          builder: (dialogContext) => PlatformAlertDialog(
            title: PlatformText(dialogContext.tr('Delete recording?')),
            content: PlatformText(
              dialogContext.trFormat(
                'This will permanently delete "{name}" and all contained files.',
                {'name': name},
              ),
            ),
            actions: [
              PlatformDialogAction(
                child: PlatformText(dialogContext.tr('Cancel')),
                onPressed: () => Navigator.pop(dialogContext, false),
              ),
              PlatformDialogAction(
                cupertino: (_, __) => CupertinoDialogActionData(
                  isDestructiveAction: true,
                ),
                child: PlatformText(dialogContext.tr('Delete')),
                onPressed: () => Navigator.pop(dialogContext, true),
              ),
            ],
          ),
        ) ??
        false;

    if (!shouldDelete) return false;

    try {
      await deleteRecordingFolder(entity.path);
      _listRecordings();
    } catch (e) {
      _logger.e('Error deleting recording: $e');
      if (mounted) {
        await _showErrorDialog(
          context.trFormat('Failed to delete recording: {error}', {'error': e}),
        );
      }
      return false;
    }
    return true;
  }

  Future<void> _handleStopRecording(SensorRecorderProvider recorder) async {
    if (_isHandlingStopAction) return;
    final shouldTurnOffSensors =
        _turnOffSensorsWhenStopping && !recorder.isDemoSession;

    setState(() {
      _isHandlingStopAction = true;
    });

    final wearablesProvider =
        shouldTurnOffSensors ? context.read<WearablesProvider>() : null;

    try {
      await recorder.stopRecording(shouldTurnOffSensors);
      if (wearablesProvider != null) {
        final futures = wearablesProvider.sensorConfigurationProviders.values
            .map((provider) => provider.turnOffAllSensors());
        await Future.wait(futures);
      }
      await _listRecordings();
    } catch (e) {
      _logger.e('Error stopping recording: $e');
      if (mounted) {
        await _showErrorDialog(
          context.trFormat('Failed to stop recording: {error}', {'error': e}),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isHandlingStopAction = false;
        });
      }
    }
  }

  void _startRecordingTimer(DateTime? start) {
    final reference = start ?? DateTime.now();
    _activeRecordingStart = reference;
    _recordingTimer?.cancel();
    setState(() {
      _turnOffSensorsWhenStopping = false;
      _elapsedRecording =
          context.read<SensorRecorderProvider>().sessionElapsed ??
              DateTime.now().difference(reference);
    });
    _recordingTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {
        final base = _activeRecordingStart ?? reference;
        _elapsedRecording =
            context.read<SensorRecorderProvider>().sessionElapsed ??
                DateTime.now().difference(base);
      });
    });
  }

  void _stopRecordingTimer() {
    _recordingTimer?.cancel();
    _recordingTimer = null;
    _activeRecordingStart = null;
    if (!mounted) return;
    setState(() {
      _turnOffSensorsWhenStopping = false;
      _elapsedRecording = Duration.zero;
    });
  }

  String _formatDuration(Duration duration) {
    String twoDigits(int n) => n.toString().padLeft(2, '0');
    final hours = twoDigits(duration.inHours);
    final minutes = twoDigits(duration.inMinutes.remainder(60));
    final seconds = twoDigits(duration.inSeconds.remainder(60));
    return '$hours:$minutes:$seconds';
  }

  @override
  void dispose() {
    _recordingTimer?.cancel();
    _recorder?.removeListener(_handleRecorderUpdate);
    super.dispose();
  }

  void _handleRecorderUpdate() {
    final recorder = _recorder;
    if (recorder == null) return;
    final isRecording = recorder.isRecording;
    final start = recorder.recordingStart;
    if (isRecording && !_lastRecordingState) {
      _startRecordingTimer(start);
    } else if (!isRecording && _lastRecordingState) {
      _stopRecordingTimer();
    } else if (isRecording &&
        _lastRecordingState &&
        start != null &&
        _activeRecordingStart != null &&
        start != _activeRecordingStart) {
      _startRecordingTimer(start);
    }
    _lastRecordingState = isRecording;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextRecorder = context.watch<SensorRecorderProvider>();
    if (nextRecorder.isRecording) _replayDemo = nextRecorder.isDemoSession;
    if (!identical(_recorder, nextRecorder)) {
      _recorder?.removeListener(_handleRecorderUpdate);
      _recorder = nextRecorder;
      _recorder?.addListener(_handleRecorderUpdate);
      _handleRecorderUpdate();
    }
  }

  Future<void> _shareFile(LocalRecorderRecordingFile file) async {
    try {
      await localRecorderShareFile(file);
    } catch (e) {
      _logger.e('Error sharing file: $e');
      if (!mounted) return;
      await LocalRecorderDialogs.showErrorDialog(
        context,
        context.trFormat('Failed to share file: {error}', {'error': e}),
      );
    }
  }

  Future<void> _shareFolder(LocalRecorderRecordingFolder folder) async {
    try {
      await localRecorderShareFolder(folder);
    } catch (e) {
      _logger.e('Error sharing folder: $e');
      if (!mounted) return;
      await LocalRecorderDialogs.showErrorDialog(
        context,
        context.trFormat('Failed to share folder: {error}', {'error': e}),
      );
    }
  }

  Future<void> _openStartCountdown(SensorRecorderProvider recorder) async {
    if (_isStartingRecording ||
        _isHandlingStopAction ||
        _isCountdownOpen ||
        recorder.isRecording) {
      return;
    }
    final participant = recorder.participants.selectedProfile;
    final visit = recorder.participants.activeVisit;
    final participantSummary = participant == null
        ? null
        : visit == null
            ? '${participant.id} · ${participant.name}'
            : '${participant.id} · ${participant.name} · ${visit.id}';
    final labelGroupName =
        context.read<LabelGroupProvider>().selectedLabelGroup?.name;
    final captureElasTech = !_replayDemo &&
        recorder.elastechBleInput?.connected == true &&
        recorder.elastechBleInput?.notificationReady == true;

    setState(() => _isCountdownOpen = true);
    try {
      await showRecordingSessionScreen(
        context: context,
        totalSeconds: _startCountdownTotalSeconds,
        participantSummary: participantSummary,
        labelGroupName: labelGroupName,
        isDemo: _replayDemo,
        onPrepareRecording: () => recorder.prepareRecording(
          captureElasTechBle: captureElasTech,
          replayDemo: _replayDemo,
        ),
        onCommitRecording: () => _startRecording(
          recorder,
          captureElasTech: captureElasTech,
        ),
        onStopRecording: () => _handleStopRecording(recorder),
      );
    } finally {
      if (mounted) {
        setState(() => _isCountdownOpen = false);
      }
    }
  }

  Future<void> _startRecording(
    SensorRecorderProvider recorder, {
    required bool captureElasTech,
  }) async {
    if (_isStartingRecording) return;
    final visit = _replayDemo ? null : recorder.participants.activeVisit;
    setState(() => _isStartingRecording = true);

    try {
      final dir = await pickRecordingDirectory(
        recordingId: visit?.nextRecordingId,
      );
      if (dir == null) {
        throw StateError('Could not create a recording directory.');
      }
      if (!await Files.isDirectoryEmpty(dir)) {
        if (!mounted) return;
        final proceed = await _askOverwriteConfirmation(context, dir);
        if (!proceed) return;
      }
      if (!_replayDemo && visit != recorder.participants.activeVisit) {
        throw StateError('The active visit changed. Start recording again.');
      }
      await recorder.startRecording(
        dir,
        captureElasTechBle: captureElasTech,
        replayDemo: _replayDemo,
      );
      await _listRecordings();
    } catch (e) {
      _logger.e('Error starting recording: $e');
      if (!mounted) rethrow;
      final detail = switch (e) {
        StateError() => context.tr(e.message),
        TimeoutException() => context.tr(
            'Bluetooth device did not respond in time. Check earbud connections and try again.',
          ),
        _ => '$e',
      };
      throw StateError(
        context.trFormat(
          'Failed to start recording: {error}',
          {'error': detail},
        ),
      );
    } finally {
      if (mounted) setState(() => _isStartingRecording = false);
    }
  }

  Future<void> _openRecordingFile(LocalRecorderRecordingFile file) async {
    try {
      await localRecorderOpenRecordingFile(file);
    } catch (_) {
      if (mounted) {
        await _showErrorDialog(
          context.tr(
            'Could not open this recording. Use Share file to open it with another app.',
          ),
        );
      }
    }
  }

  Future<void> _openAllRecordingsPage({required bool isRecording}) async {
    await context.push('/recordings', extra: isRecording);
    await _listRecordings();
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<SensorRecorderProvider>(
      builder: (context, recorder, _) {
        final isRecording = recorder.isRecording;
        final participant = recorder.participants.selectedProfile;
        final visit = recorder.participants.activeVisit;
        final belt = recorder.elastechBleInput;
        final beltConnected =
            belt?.connected == true && belt?.notificationReady == true;
        final hasInputs = recorder.hasSensorsConnected ||
            beltConnected ||
            recorder.hasOfficialPolarInput ||
            recorder.isAudioInputEnabled ||
            _replayDemo;
        final isBusy =
            _isStartingRecording || _isHandlingStopAction || _isCountdownOpen;
        // Same protocol gate as the capture wall: both earbuds, ElasTech,
        // Polar H10, a working audio input and an active visit are all
        // mandatory for a real session; only the demo is exempt.
        final missingDevices = RequiredCaptureInputs.missingDevices(
          earableCount: context.watch<WearablesProvider>().wearables.length,
          beltReady: beltConnected,
          polarConnected: recorder.polarSdk.connected,
          audioReady: recorder.isAudioInputSelected &&
              recorder.isAudioInputSourceAvailable,
        );
        final canStartRecording = !recorder.isRecordingLocked &&
            !isBusy &&
            (_replayDemo ||
                (missingDevices.isEmpty &&
                    RequiredCaptureInputs.participantReady(
                      participantSelected: participant != null,
                      visitActive: visit != null,
                    ) &&
                    belt?.connecting != true &&
                    !recorder.isParticipantChangePending));
        final researchStatus = recorder.researchCaptureStatus;
        final hasRecordings = _recordings.isNotEmpty;
        final latestRecording = hasRecordings ? _recordings.first : null;
        final selectedLabelGroup =
            context.watch<LabelGroupProvider>().selectedLabelGroup;
        final labelControls = !isRecording || selectedLabelGroup != null
            ? _LocalRecorderLabelSection(
                isRecording: isRecording,
                labelGroup: selectedLabelGroup,
              )
            : null;

        return SafeArea(
          top: false,
          child: RefreshIndicator(
            onRefresh: _listRecordings,
            child: ListView(
              padding: SensorPageSpacing.pagePaddingWithBottomInset(context),
              children: [
                if (!kIsWeb && !_replayDemo)
                  Card(
                    margin: const EdgeInsets.only(
                      bottom: SensorPageSpacing.sectionGap,
                    ),
                    child: ListTile(
                      leading: const Icon(Icons.badge_outlined),
                      title: Text(context.tr('Participant')),
                      subtitle: Text(
                        recorder.participantLoadError ??
                            (participant == null
                                ? context.tr('No participant selected')
                                : visit == null
                                    ? '${participant.id} · ${participant.name}\n${context.tr('Start or resume a visit')}'
                                    : '${participant.id} · ${participant.name}\n'
                                        '${visit.id} · ${MaterialLocalizations.of(context).formatCompactDate(visit.startedAt.toLocal())}'),
                      ),
                      isThreeLine: participant != null,
                      trailing: recorder.isRecordingLocked
                          ? null
                          : const Icon(Icons.chevron_right),
                      onTap: recorder.isRecordingLocked || isBusy
                          ? null
                          : () =>
                              showResearchParticipantDialog(context, recorder),
                    ),
                  ),
                LocalRecorderRecordingCard(
                  isRecording: isRecording,
                  isStartingRecording: _isStartingRecording,
                  hasSensorsConnected: hasInputs,
                  canStartRecording: canStartRecording,
                  isHandlingStopAction:
                      _isHandlingStopAction || _isStartingRecording,
                  turnOffSensorsWhenStopping: _turnOffSensorsWhenStopping,
                  elapsedRecordingLabel: _formatDuration(_elapsedRecording),
                  onStartRecording: () => _openStartCountdown(recorder),
                  onTurnOffSensorsWhenStoppingChanged: (value) {
                    setState(() {
                      _turnOffSensorsWhenStopping = value;
                    });
                  },
                  onStopRecording: () => _handleStopRecording(recorder),
                  labelControls: labelControls,
                ),
                if (!kIsWeb)
                  ResearchDashboard(
                    usesEarableSdStorage: recorder.usesEarableSdStorage,
                    recordPhoneAudio: recorder.isAudioInputEnabled,
                    audioInputLabel: recorder.appliedAudioInputSource?.label ??
                        recorder.selectedAudioInputSource?.label,
                    audioInputSelectionPending:
                        recorder.isAudioInputSelectionPending,
                    polar: recorder.polarSdk,
                    telemetry: recorder.captureTelemetry,
                    wearables: context.watch<WearablesProvider>().wearables,
                    recording: isRecording,
                    busy: isBusy,
                    demo: _replayDemo,
                    onDemoChanged: (value) =>
                        setState(() => _replayDemo = value),
                    beltEnabled: beltConnected,
                    beltStatus: belt == null
                        ? null
                        : belt.error ??
                            (isRecording && beltConnected && !_replayDemo
                                ? researchStatus
                                : null),
                  ),
                if (isRecording && researchStatus != null)
                  OutlinedButton(
                    onPressed: _isHandlingStopAction
                        ? null
                        : recorder.markResearchSyncEvent,
                    child: Text(context.tr('Mark sync event')),
                  ),
                const SizedBox(height: SensorPageSpacing.sectionGap),
                Text(
                  context.tr('Recordings'),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                if (!hasRecordings) const LocalRecorderEmptyStateCard(),
                if (latestRecording != null)
                  LocalRecorderRecordingFolderCard(
                    folder: latestRecording,
                    isCurrentRecording: isRecording ||
                        _isStartingRecording ||
                        _isHandlingStopAction,
                    isExpanded: _expandedFolders.contains(latestRecording.path),
                    files: _expandedFolders.contains(latestRecording.path)
                        ? _getFilesInFolder(latestRecording)
                        : const <LocalRecorderRecordingFile>[],
                    updatedLabel: context.trFormat(
                      'Updated {time}',
                      {
                        'time': localRecorderFormatDateTime(
                          latestRecording.updatedAt,
                        ),
                      },
                    ),
                    onToggleExpanded: () async {
                      final path = latestRecording.path;
                      final isExpanding = !_expandedFolders.contains(path);

                      if (isExpanding) {
                        // 1. Fetch the absolute latest data from SharedPreferences
                        final allFolders = await listRecordingFolders();

                        // 2. Find the version of this folder that actually has the files populated
                        final freshFolder = allFolders.firstWhere(
                          (f) => f.path == path,
                          orElse: () => latestRecording,
                        );

                        if (mounted) {
                          setState(() {
                            // 3. Update the files list in our current reference so the UI sees them
                            latestRecording.files.clear();
                            latestRecording.files.addAll(freshFolder.files);

                            // 4. Mark as expanded
                            _expandedFolders.add(path);
                          });
                        }
                      } else {
                        setState(() {
                          _expandedFolders.remove(path);
                        });
                      }
                    },
                    onShareFolder: () => _shareFolder(latestRecording),
                    onDeleteFolder: () async {
                      final deleted =
                          await _confirmAndDeleteRecording(latestRecording);
                      if (!deleted) return;
                      setState(() {
                        _expandedFolders.remove(latestRecording.path);
                      });
                    },
                    onShareFile: _shareFile,
                    onOpenFile: _openRecordingFile,
                    formatFileSize: localRecorderFormatFileSize,
                  ),
                LocalRecorderSeeAllRecordingsTile(
                  recordingCount: _recordings.length,
                  onTap: () => _openAllRecordingsPage(
                    isRecording: isRecording ||
                        _isStartingRecording ||
                        _isHandlingStopAction,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _LocalRecorderLabelSection extends StatelessWidget {
  const _LocalRecorderLabelSection({
    required this.isRecording,
    required this.labelGroup,
  });

  final bool isRecording;
  final LabelGroup? labelGroup;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final group = labelGroup;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!isRecording) const LabelGroupSelector(showHelperText: false),
        if (group != null) ...[
          if (!isRecording) const SizedBox(height: 14),
          Text(
            context.tr(isRecording ? 'Current Segment' : 'Available Labels'),
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          if (!isRecording) ...[
            const SizedBox(height: 2),
            Text(
              context.tr('Start recording to tap labels in the floating bar.'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: 10),
          ActiveLabelBar(
            labelGroup: group,
            selectionEnabled: isRecording,
            showNoLabelOption: isRecording,
          ),
        ],
      ],
    );
  }
}

Future<bool> _askOverwriteConfirmation(
  BuildContext context,
  String dirPath,
) async {
  return await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: PlatformText(ctx.tr('Directory not empty')),
          content: PlatformText(
            ctx.trFormat(
              '"{dir}" already contains files or folders.\n\nNew sensor files will be added; existing files with the same names will be overwritten. Continue anyway?',
              {'dir': dirPath},
            ),
          ),
          actions: [
            PlatformTextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: PlatformText(ctx.tr('Cancel')),
            ),
            PlatformTextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: PlatformText(ctx.tr('Continue')),
            ),
          ],
        ),
      ) ??
      false;
}
