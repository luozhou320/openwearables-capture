import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:logger/logger.dart';
import 'package:open_wearable/l10n/app_l10n.dart';
import 'package:open_wearable/models/required_capture_inputs.dart';
import 'package:open_wearable/theme/app_theme.dart';
import 'package:open_wearable/view_models/label_group_provider.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:open_wearable/view_models/wearables_provider.dart';
import 'package:open_wearable/widgets/capture_shell/breath_sound_page.dart';
import 'package:open_wearable/widgets/devices/capture_device_pages.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/local_recorder_files.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/local_recorder_storage.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/recording_session_screen.dart';
import 'package:open_wearable/widgets/settings/research_participant_dialog.dart';
import 'package:provider/provider.dart';

final _logger = Logger();

/// Readiness wall: participant bar, a live tile per input, and one dominant
/// start action that only lights up when every required input is ready.
class CaptureHomePage extends StatefulWidget {
  const CaptureHomePage({super.key});

  @override
  State<CaptureHomePage> createState() => _CaptureHomePageState();
}

class _CaptureHomePageState extends State<CaptureHomePage> {
  static const int _startCountdownTotalSeconds = 3;

  bool _replayDemo = false;
  bool _hadRealInputs = false;
  bool _isStartingRecording = false;
  bool _isCountdownOpen = false;

  bool get _isBusy => _isStartingRecording || _isCountdownOpen;

  SensorRecorderProvider? _recorderRef;

  @override
  void initState() {
    super.initState();
    // Keep the platform audio source list fresh while the wall is visible so
    // the tile notices an unplugged or reconnected microphone.
    _recorderRef = context.read<SensorRecorderProvider>();
    _recorderRef?.startAudioInputSourceRefresh();
  }

  @override
  void dispose() {
    _recorderRef?.stopAudioInputSourceRefresh();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final recorder = context.watch<SensorRecorderProvider>();
    final wearables = context.watch<WearablesProvider>();
    if (recorder.isRecording) _replayDemo = recorder.isDemoSession;

    final belt = recorder.elastechBleInput;
    final beltConnected = belt?.connected == true && belt?.notificationReady == true;
    final polar = recorder.polarSdk;
    final audioEnabled = recorder.isAudioInputEnabled;
    final earableCount = wearables.wearables.length;

    // The moment a real input appears, demo replay switches itself off so a
    // real session can never silently record synthetic data. The user can
    // still re-enable the demo afterwards as an explicit choice.
    final realInputs =
        earableCount > 0 || beltConnected || polar.connected || audioEnabled;
    if (realInputs &&
        !_hadRealInputs &&
        !recorder.isRecordingLocked &&
        !_isBusy) {
      if (_replayDemo) {
        _replayDemo = false;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                context.tr('Demo replay turned off: real devices connected'),
              ),
            ),
          );
        });
      }
    }
    _hadRealInputs = realInputs;

    final participant = recorder.participants.selectedProfile;
    final visit = recorder.participants.activeVisit;
    // Protocol gate: both earbuds, ElasTech, Polar H10 and a working audio
    // input are all mandatory for a real session, plus a selected participant
    // with an active visit. Demo replay is the only exempt path.
    final missingDevices = RequiredCaptureInputs.missingDevices(
      earableCount: earableCount,
      beltReady: beltConnected,
      polarConnected: polar.connected,
      audioReady: recorder.isAudioInputSelected &&
          recorder.isAudioInputSourceAvailable,
    );
    final participantReady = RequiredCaptureInputs.participantReady(
      participantSelected: participant != null,
      visitActive: visit != null,
    );
    final canStart = !recorder.isRecordingLocked &&
        !_isBusy &&
        (_replayDemo ||
            (missingDevices.isEmpty &&
                participantReady &&
                belt?.connecting != true &&
                !recorder.isParticipantChangePending));

    return SafeArea(
      bottom: false,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 140),
        children: [
          Row(
            children: [
              Text(
                context.tr('Capture'),
                style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surface,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: Theme.of(context).colorScheme.outlineVariant,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: Image.asset(
                        'assets/branding/AppIcon_1024x1024.png',
                        width: 20,
                        height: 20,
                        fit: BoxFit.cover,
                      ),
                    ),
                    const SizedBox(width: 7),
                    Text(
                      'Asthlete',
                      style: Theme.of(context).textTheme.labelLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.2,
                          ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          _ParticipantBar(
            participantLabel: participant == null
                ? null
                : '${participant.id} · ${participant.name}',
            visitLabel: visit?.id,
            locked: recorder.isRecordingLocked || _isBusy,
            onTap: () => showResearchParticipantDialog(context, recorder),
          ),
          const SizedBox(height: 20),
          GridView.count(
            crossAxisCount: 2,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            mainAxisSpacing: 12,
            crossAxisSpacing: 12,
            childAspectRatio: 1.5,
            children: [
              _DeviceTile(
                icon: Icons.headphones_outlined,
                name: 'OpenEarable',
                value: earableCount > 0 ? '$earableCount' : '--',
                unit: earableCount > 0 ? context.tr('connected') : null,
                state: earableCount > 0
                    ? _TileState.ready
                    : _TileState.idle,
                onTap: () => context.push('/connect-devices'),
              ),
              ListenableBuilder(
                listenable: polar,
                builder: (context, _) => _DeviceTile(
                  icon: Icons.monitor_heart_outlined,
                  name: 'Polar H10',
                  value: polar.connected ? '${polar.bpm ?? '--'}' : '--',
                  unit: polar.connected ? 'bpm' : null,
                  state: !polar.connected
                      ? (polar.connecting || polar.reconnecting
                          ? _TileState.pending
                          : _TileState.idle)
                      : (polar.bpm != null ? _TileState.ready : _TileState.pending),
                  onTap: () => context.push(polarH10DevicePath),
                ),
              ),
              if (belt != null)
                ListenableBuilder(
                  listenable: belt,
                  builder: (context, _) => _DeviceTile(
                    icon: Icons.air,
                    name: 'ElasTech',
                    value: belt.connected
                        ? (belt.notificationReady
                            ? context.tr('Receiving')
                            : context.tr('Preparing data…'))
                        : '--',
                    state: belt.connected
                        ? (belt.notificationReady
                            ? _TileState.ready
                            : _TileState.pending)
                        : (belt.connecting ? _TileState.pending : _TileState.idle),
                    onTap: () => context.push(elastechDevicePath),
                  ),
                ),
              _DeviceTile(
                icon: Icons.mic_none_outlined,
                name: context.tr('Breath sound'),
                value: !recorder.isAudioInputSelected
                    ? context.tr('Off')
                    : (recorder.isAudioInputSourceAvailable
                        ? context.tr('On')
                        : context.tr('Not detected')),
                unit: recorder.isAudioInputSelected &&
                        recorder.isAudioInputSourceAvailable
                    ? (recorder.appliedAudioInputSource?.label ??
                        recorder.selectedAudioInputSource?.label)
                    : null,
                state: !recorder.isAudioInputSelected
                    ? _TileState.idle
                    : (recorder.isAudioInputSourceAvailable
                        ? _TileState.ready
                        : _TileState.warning),
                onTap: () => context.push(breathSoundPath),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: Text(context.tr('Demo replay')),
            subtitle: Text(
              context.tr('Test the dashboard and export without hardware.'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            value: _replayDemo,
            onChanged: recorder.isRecordingLocked || _isBusy
                ? null
                : (value) => setState(() => _replayDemo = value),
          ),
          const SizedBox(height: 24),
          Center(
            child: _StartButton(
              enabled: canStart || recorder.isRecording,
              recording: recorder.isRecording,
              onPressed: () => _openStartCountdown(recorder),
            ),
          ),
          const SizedBox(height: 12),
          Center(
            child: Text(
              recorder.isRecording
                  ? context.tr('Recording in progress · tap to return')
                  : canStart
                      ? context.tr('All inputs ready')
                      : _gateHint(
                          context,
                          missingDevices: missingDevices,
                          demoSelected: _replayDemo,
                          participantSelected: participant != null,
                          visitStarted: visit != null,
                        ),
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
              textAlign: TextAlign.center,
            ),
          ),
        ],
      ),
    );
  }

  String _gateHint(
    BuildContext context, {
    required List<String> missingDevices,
    required bool demoSelected,
    required bool participantSelected,
    required bool visitStarted,
  }) {
    // With the demo switch on the start action is already unlocked, so the
    // hint only needs to cover the real-capture requirements.
    if (!demoSelected && missingDevices.isNotEmpty) {
      final names = missingDevices.map((name) => context.tr(name)).join(' · ');
      return '${context.tr('Missing')}: $names';
    }
    if (!demoSelected && !participantSelected) {
      return context.tr('Select a participant to begin');
    }
    if (!demoSelected && !visitStarted) {
      return context.tr('Start or resume a visit');
    }
    return context.tr('Waiting for inputs');
  }

  Future<void> _openStartCountdown(SensorRecorderProvider recorder) async {
    if (_isStartingRecording || _isCountdownOpen) return;
    if (recorder.isRecording) {
      // The session is already running: the big red button reopens the
      // minimized cockpit instead of starting (or stopping) anything.
      await resumeRecordingCockpit(context, recorder);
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
    final belt = recorder.elastechBleInput;
    final captureElasTech = !_replayDemo &&
        belt?.connected == true &&
        belt?.notificationReady == true;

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
        onCommitRecording: () => _commitRecording(
          recorder,
          captureElasTech: captureElasTech,
        ),
        onStopRecording: () => _stopRecording(recorder),
      );
    } finally {
      if (mounted) setState(() => _isCountdownOpen = false);
    }
  }

  Future<void> _commitRecording(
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
        final proceed = await _confirmOverwrite(context, dir);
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
    } catch (error) {
      _logger.e('Error starting recording: $error');
      rethrow;
    } finally {
      if (mounted) setState(() => _isStartingRecording = false);
    }
  }

  Future<void> _stopRecording(SensorRecorderProvider recorder) async {
    try {
      await recorder.stopRecording(false);
    } catch (error) {
      _logger.e('Error stopping recording: $error');
      rethrow;
    }
  }

  Future<bool> _confirmOverwrite(BuildContext context, String dirPath) async {
    return await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(dialogContext.tr('Directory not empty')),
            content: Text(
              dialogContext.trFormat(
                'The folder "{name}" already contains files. Overwrite them?',
                {'name': dirPath.split(Platform.pathSeparator).last},
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: Text(dialogContext.tr('Cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: Text(dialogContext.tr('Overwrite')),
              ),
            ],
          ),
        ) ??
        false;
  }
}

enum _TileState { idle, pending, ready, warning }

class _DeviceTile extends StatelessWidget {
  const _DeviceTile({
    required this.icon,
    required this.name,
    required this.value,
    required this.state,
    this.unit,
    this.onTap,
  });

  final IconData icon;
  final String name;
  final String value;
  final String? unit;
  final _TileState state;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final stateColor = switch (state) {
      _TileState.ready => AppTheme.instrumentReady,
      _TileState.pending => AppTheme.instrumentWarning,
      _TileState.warning => AppTheme.instrumentWarning,
      _TileState.idle => colors.onSurfaceVariant,
    };
    return Material(
      color: colors.surface,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: colors.outlineVariant),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(icon, size: 18, color: colors.onSurfaceVariant),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelLarge?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                    ),
                  ),
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: stateColor,
                    ),
                  ),
                ],
              ),
              const Spacer(),
              Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
              ),
              if (unit != null)
                Text(
                  unit!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ParticipantBar extends StatelessWidget {
  const _ParticipantBar({
    required this.participantLabel,
    required this.visitLabel,
    required this.locked,
    required this.onTap,
  });

  final String? participantLabel;
  final String? visitLabel;
  final bool locked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: locked ? null : onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: colors.outlineVariant),
          ),
          child: Row(
            children: [
              Icon(Icons.badge_outlined, color: colors.onSurfaceVariant),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      participantLabel ?? context.tr('Select participant'),
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                    ),
                    if (visitLabel != null)
                      Text(
                        visitLabel!,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                      ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, color: colors.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }
}

/// The single dominant action of the screen, mirroring the DJI record
/// button: a large gradient ring that lights up green when every input is
/// ready, glows softly, compresses under the finger, and breathes red while
/// a session is live.
class _StartButton extends StatefulWidget {
  const _StartButton({
    required this.enabled,
    required this.recording,
    required this.onPressed,
  });

  final bool enabled;
  final bool recording;
  final VoidCallback onPressed;

  @override
  State<_StartButton> createState() => _StartButtonState();
}

class _StartButtonState extends State<_StartButton>
    with SingleTickerProviderStateMixin {
  bool _pressed = false;
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1300),
  );

  bool get _active => widget.enabled || widget.recording;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncPulse();
  }

  @override
  void didUpdateWidget(covariant _StartButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncPulse();
  }

  void _syncPulse() {
    final shouldPulse =
        widget.recording && !MediaQuery.disableAnimationsOf(context);
    if (shouldPulse && !_pulse.isAnimating) {
      _pulse.repeat(reverse: true);
    } else if (!shouldPulse && _pulse.isAnimating) {
      _pulse.stop();
      _pulse.value = 0;
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final accent = widget.recording
        ? AppTheme.instrumentRecord
        : AppTheme.instrumentReady;
    return Semantics(
      button: true,
      enabled: _active,
      label: context.tr(
        widget.recording ? 'Return to recording cockpit' : 'Start recording',
      ),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: _active ? (_) => setState(() => _pressed = true) : null,
        onTapUp: _active
            ? (_) {
                setState(() => _pressed = false);
                widget.onPressed();
              }
            : null,
        onTapCancel:
            _active ? () => setState(() => _pressed = false) : null,
        child: AnimatedScale(
          scale: _pressed ? 0.94 : 1,
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
          child: SizedBox(
            width: 124,
            height: 124,
            child: AnimatedBuilder(
              animation: _pulse,
              builder: (context, child) => Stack(
                alignment: Alignment.center,
                children: [
                  // Breathing halo while a session is live: communicates
                  // "recording in progress" without any text.
                  if (widget.recording && _pulse.isAnimating)
                    Transform.scale(
                      scale: 1 + 0.08 * _pulse.value,
                      child: Container(
                        width: 112,
                        height: 112,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: accent.withValues(
                              alpha: 0.45 * (1 - _pulse.value) + 0.08,
                            ),
                            width: 3,
                          ),
                        ),
                      ),
                    ),
                  child!,
                ],
              ),
              child: Container(
                width: 108,
                height: 108,
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: _active
                      ? LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [
                            Color.lerp(accent, Colors.white, 0.25)!,
                            accent,
                            Color.lerp(accent, Colors.black, 0.22)!,
                          ],
                        )
                      : null,
                  border: _active
                      ? null
                      : Border.all(color: colors.outlineVariant, width: 4),
                  boxShadow: _active
                      ? [
                          BoxShadow(
                            color: accent.withValues(alpha: 0.32),
                            blurRadius: 26,
                            spreadRadius: -2,
                          ),
                        ]
                      : null,
                ),
                child: Container(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: AppTheme.instrumentBackground,
                  ),
                  child: Center(
                    child: Container(
                      width: 76,
                      height: 76,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: _active
                            ? LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [
                                  Color.lerp(accent, Colors.white, 0.18)!,
                                  Color.lerp(accent, Colors.black, 0.12)!,
                                ],
                              )
                            : null,
                        color: _active
                            ? null
                            : colors.surfaceContainerHighest,
                        boxShadow: _active
                            ? const [
                                BoxShadow(
                                  color: Colors.black38,
                                  blurRadius: 10,
                                  offset: Offset(0, 3),
                                ),
                              ]
                            : null,
                      ),
                      child: Icon(
                        widget.recording
                            ? Icons.open_in_full_rounded
                            : Icons.play_arrow_rounded,
                        size: 40,
                        color: _active ? Colors.white : colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
