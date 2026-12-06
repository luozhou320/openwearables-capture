import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:open_wearable/l10n/app_l10n.dart';
import 'package:open_wearable/models/capture_device_readiness.dart';
import 'package:open_wearable/models/polar_heart_rate_stats.dart';
import 'package:open_wearable/theme/app_theme.dart';
import 'package:open_wearable/view_models/capture_timer_controller.dart';
import 'package:open_wearable/view_models/event_mark_provider.dart';
import 'package:open_wearable/view_models/label_group_provider.dart';
import 'package:open_wearable/view_models/label_provider.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/labels/active_label_bar.dart';
import 'package:open_wearable/widgets/sensors/values/polar_heart_rate_summary.dart';
import 'package:provider/provider.dart';

/// Opens the single highest-priority recording route. Preparation starts
/// immediately; commit remains gated by both the countdown and all-green
/// hardware readiness. The same route becomes the full-screen live cockpit.
///
/// With [resumeRecording] the route reopens straight into the live cockpit
/// of an already-running session (after the operator minimized it) — no
/// countdown, no preparation, no commit.
Future<void> showRecordingSessionScreen({
  required BuildContext context,
  required Future<void> Function() onPrepareRecording,
  required Future<void> Function() onCommitRecording,
  required Future<void> Function() onStopRecording,
  int totalSeconds = 3,
  String? participantSummary,
  String? labelGroupName,
  bool isDemo = false,
  bool resumeRecording = false,
}) {
  // Genie signal: true while the route should collapse toward / grow back
  // from the Capture wall's big red return button (bottom-center); false for
  // a plain fade (startup, cancel, stop). Minimize/stop flip it before pop.
  final minimizeToDock = ValueNotifier<bool>(resumeRecording);
  final reduceMotion = MediaQuery.disableAnimationsOf(context);
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: false,
    barrierLabel: context.tr('Recording session'),
    barrierColor: Colors.transparent,
    transitionDuration: reduceMotion
        ? Duration.zero
        : Duration(milliseconds: resumeRecording ? 280 : 180),
    pageBuilder: (dialogContext, _, __) => RecordingSessionScreen(
      onPrepareRecording: onPrepareRecording,
      onCommitRecording: onCommitRecording,
      onStopRecording: onStopRecording,
      totalSeconds: totalSeconds,
      participantSummary: participantSummary,
      labelGroupName: labelGroupName,
      isDemo: isDemo,
      resumeRecording: resumeRecording,
      minimizeSignal: minimizeToDock,
    ),
    transitionBuilder: (dialogContext, animation, _, child) {
      if (MediaQuery.disableAnimationsOf(dialogContext)) return child;
      return ValueListenableBuilder<bool>(
        valueListenable: minimizeToDock,
        builder: (context, genie, _) {
          if (!genie) {
            return FadeTransition(
              opacity: CurvedAnimation(
                parent: animation,
                curve: Curves.easeOut,
              ),
              child: child,
            );
          }
          // Genie-style: decelerate while arriving, accelerate while
          // leaving, toward the wall's return button. Transform/opacity only.
          final curved = CurvedAnimation(
            parent: animation,
            curve: Curves.easeOutCubic,
            reverseCurve: Curves.easeInCubic,
          );
          return FadeTransition(
            opacity: curved,
            child: ScaleTransition(
              scale: Tween<double>(begin: 0.15, end: 1).animate(curved),
              alignment: const Alignment(0, 1),
              child: child,
            ),
          );
        },
      );
    },
  );
}

/// Module-level guard so a double tap can never open two cockpit routes on
/// top of each other.
bool _cockpitRouteOpen = false;

/// Reopens the full-screen cockpit of the already-running session — no
/// countdown, no preparation, no second commit. Invoked by the Capture
/// wall's big red button while a session is live.
Future<void> resumeRecordingCockpit(
  BuildContext context,
  SensorRecorderProvider recorder,
) async {
  if (_cockpitRouteOpen || !recorder.isRecording || !context.mounted) return;
  _cockpitRouteOpen = true;
  final participant = recorder.participants.selectedProfile;
  final visit = recorder.participants.activeVisit;
  final participantSummary = participant == null
      ? null
      : visit == null
          ? '${participant.id} · ${participant.name}'
          : '${participant.id} · ${participant.name} · ${visit.id}';
  final labelGroupName =
      context.read<LabelGroupProvider>().selectedLabelGroup?.name;
  try {
    await showRecordingSessionScreen(
      context: context,
      participantSummary: participantSummary,
      labelGroupName: labelGroupName,
      isDemo: recorder.isDemoSession,
      resumeRecording: true,
      onPrepareRecording: () async {},
      onCommitRecording: () async {},
      onStopRecording: () async {
        try {
          await recorder.stopRecording(false);
        } catch (error) {
          rethrow;
        }
      },
    );
  } finally {
    _cockpitRouteOpen = false;
  }
}

class RecordingSessionScreen extends StatefulWidget {
  const RecordingSessionScreen({
    super.key,
    required this.onPrepareRecording,
    required this.onCommitRecording,
    required this.onStopRecording,
    this.totalSeconds = 3,
    this.participantSummary,
    this.labelGroupName,
    this.isDemo = false,
    this.resumeRecording = false,
    this.minimizeSignal,
  });

  final Future<void> Function() onPrepareRecording;
  final Future<void> Function() onCommitRecording;
  final Future<void> Function() onStopRecording;
  final int totalSeconds;
  final String? participantSummary;
  final String? labelGroupName;
  final bool isDemo;

  /// Reopens the cockpit of a session that is already recording. Skips the
  /// countdown and never calls prepare/commit again.
  final bool resumeRecording;

  /// Flipped before popping: true = genie into the dock button, false =
  /// plain fade (stop/cancel). Owned by [showRecordingSessionScreen].
  final ValueNotifier<bool>? minimizeSignal;

  @override
  State<RecordingSessionScreen> createState() => _RecordingSessionScreenState();
}

class _RecordingSessionScreenState extends State<RecordingSessionScreen> {
  Timer? _countdownTimer;
  late int _secondsRemaining;
  bool _countdownDone = false;
  bool _preparationComplete = false;
  bool _starting = false;
  bool _recording = false;
  bool _cancelling = false;
  bool _stopping = false;
  String? _error;
  // Held in State so the cockpit scroll offset survives the 250 ms ticker
  // rebuilds and event-mark notifications. Recreating the Scrollable (or its
  // position) mid-gesture makes taps land on whatever the scroll animation
  // is passing over — that is how a segment got finished by accident.
  final ScrollController _cockpitScroll = ScrollController();

  @override
  void initState() {
    super.initState();
    if (widget.resumeRecording) {
      // Returning to an already-running session: land directly on the live
      // cockpit. The recorder owns the session; this route is just a view.
      _secondsRemaining = 0;
      _countdownDone = true;
      _preparationComplete = true;
      _recording = true;
      return;
    }
    _secondsRemaining = math.max(1, widget.totalSeconds);
    HapticFeedback.selectionClick();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted || _countdownDone || _cancelling || _starting) {
        timer.cancel();
        return;
      }
      final next = _secondsRemaining - 1;
      if (next <= 0) {
        timer.cancel();
        setState(() => _countdownDone = true);
        _tryCommit();
      } else {
        HapticFeedback.selectionClick();
        setState(() => _secondsRemaining = next);
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _prepare());
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    _cockpitScroll.dispose();
    super.dispose();
  }

  Future<void> _prepare() async {
    try {
      await widget.onPrepareRecording();
      if (!mounted) return;
      if (_cancelling) {
        Navigator.of(context).pop();
        return;
      }
      setState(() => _preparationComplete = true);
      _tryCommit();
    } catch (error) {
      if (!mounted) return;
      if (_cancelling ||
          error.toString().contains('Recording preparation cancelled')) {
        Navigator.of(context).pop();
        return;
      }
      setState(() => _error = error.toString());
    }
  }

  void _startNow() {
    if (_starting || _recording || _cancelling) return;
    _countdownTimer?.cancel();
    setState(() => _countdownDone = true);
    _tryCommit();
  }

  Future<void> _tryCommit() async {
    if (!_countdownDone ||
        !_preparationComplete ||
        _starting ||
        _recording ||
        _cancelling ||
        _error != null ||
        !mounted) {
      return;
    }
    final recorder = context.read<SensorRecorderProvider>();
    if (!recorder.allDevicesReady) return;
    setState(() => _starting = true);
    try {
      await widget.onCommitRecording();
      if (!mounted) return;
      if (recorder.isRecording) {
        HapticFeedback.mediumImpact();
        setState(() {
          _recording = true;
          _starting = false;
        });
      } else {
        // A directory picker can close without starting a session. Do not keep
        // clocks, SD selections, or Polar startup streams reserved afterwards.
        await recorder.cancelRecordingPreparation();
        if (mounted) Navigator.of(context).pop();
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _starting = false;
        _error = error.toString();
      });
    }
  }

  Future<void> _cancelPreparation() async {
    if (_starting || _recording || _cancelling) return;
    _countdownTimer?.cancel();
    setState(() => _cancelling = true);
    final recorder = context.read<SensorRecorderProvider>();
    await recorder.cancelRecordingPreparation();
    if ((_preparationComplete || _error != null) && mounted) {
      Navigator.of(context).pop();
    }
  }

  /// Folds the cockpit away while the session keeps recording. The recorder
  /// owns the session globally, so popping this route never stops capture;
  /// the Capture wall and the dock button reopen it via `resumeRecording`.
  void _minimize() {
    if (!_recording || _stopping) return;
    widget.minimizeSignal?.value = true;
    Navigator.of(context).pop();
  }

  /// Stops after the hold-to-stop button completed its hold. No confirmation
  /// dialog: the 1.5 s deliberate hold is the confirmation.
  Future<void> _stopRecording() async {
    if (_stopping) return;
    setState(() => _stopping = true);
    try {
      await widget.onStopRecording();
      // The session ended — fade out instead of genie-ing into the dock.
      widget.minimizeSignal?.value = false;
      if (mounted) Navigator.of(context).pop();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _stopping = false;
        _error = error.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        // The system back gesture minimizes the cockpit instead of leaving
        // the recording workflow; startup still requires explicit cancel.
        if (!didPop) _minimize();
      },
      child: Scaffold(
        key: const Key('recording-session-screen'),
        backgroundColor: AppTheme.instrumentBackground,
        body: SafeArea(
          child: _recording ? _buildRecording(context) : _buildStartup(context),
        ),
      ),
    );
  }

  Widget _buildStartup(BuildContext context) {
    final theme = Theme.of(context);
    final recorder = context.watch<SensorRecorderProvider>();
    final allReady = recorder.allDevicesReady && _preparationComplete;
    final waiting = _countdownDone && !_starting && _error == null;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _SessionHeader(
                title: context.tr('Prepare recording'),
                participantSummary: widget.participantSummary,
                labelGroupName: widget.labelGroupName,
                isDemo: widget.isDemo,
                onClose: _starting || _cancelling ? null : _cancelPreparation,
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Column(
                    children: [
                      _StartupIndicator(
                        secondsRemaining: _secondsRemaining,
                        totalSeconds: math.max(1, widget.totalSeconds),
                        countdownDone: _countdownDone,
                        allReady: allReady,
                        error: _error != null,
                      ),
                      const SizedBox(height: 20),
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          context.tr(
                            _error != null
                                ? 'Recording could not start'
                                : _starting
                                    ? 'Starting capture…'
                                    : allReady && _countdownDone
                                        ? 'All devices ready'
                                        : waiting
                                            ? 'Waiting for all devices'
                                            : 'Get ready to record',
                          ),
                          textAlign: TextAlign.center,
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        context.tr(
                          _starting
                              ? 'Opening session files and starting recorders.'
                              : 'Preparation runs during the countdown. Capture starts only after every required input is ready.',
                        ),
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      if (_error case final error?) ...[
                        const SizedBox(height: 16),
                        _InlineError(message: error),
                      ],
                      const SizedBox(height: 24),
                      _DeviceChecklist(devices: recorder.deviceReadiness),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              if (_error != null)
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        key: const Key('session-close-preparation'),
                        style: _secondaryButtonStyle,
                        onPressed: _cancelPreparation,
                        child: Text(context.tr('Close')),
                      ),
                    ),
                  ],
                )
              else if (_starting || _cancelling)
                SizedBox(
                  height: 56,
                  child: Center(
                    child: Text(
                      context.tr(_cancelling ? 'Cancelling…' : 'Starting…'),
                      style: theme.textTheme.labelLarge,
                    ),
                  ),
                )
              else
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        key: const Key('session-cancel-preparation'),
                        style: _secondaryButtonStyle,
                        onPressed: _cancelPreparation,
                        child: Text(context.tr('Cancel')),
                      ),
                    ),
                    if (!_countdownDone) ...[
                      const SizedBox(width: 12),
                      Expanded(
                        child: FilledButton.icon(
                          key: const Key('session-start-now'),
                          style: _primaryButtonStyle(context),
                          onPressed: _startNow,
                          icon: const Icon(Icons.play_arrow_rounded),
                          label: Text(context.tr('Start when ready')),
                        ),
                      ),
                    ],
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRecording(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final recorder = context.watch<SensorRecorderProvider>();
    final timer = context.watch<CaptureTimerController>();
    final health = recorder.liveDeviceHealth;
    final hasWarning = health.any(
      (device) =>
          device.state == CaptureDeviceReadinessState.warning ||
          device.state == CaptureDeviceReadinessState.error,
    );
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
          child: Semantics(
            liveRegion: true,
            child: _SessionHeader(
              title: context.tr('Recording in progress'),
              participantSummary: widget.participantSummary,
              labelGroupName: widget.labelGroupName,
              isDemo: widget.isDemo,
              status: hasWarning
                  ? context.tr('Attention required')
                  : context.tr('Inputs active'),
              warning: hasWarning,
              onMinimize: _stopping ? null : _minimize,
            ),
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            key: const Key('cockpit-scroll'),
            controller: _cockpitScroll,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      context.tr('TOTAL RECORDING TIME'),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: colors.onSurfaceVariant,
                        letterSpacing: 1.1,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      CaptureTimerController.formatDuration(timer.elapsed),
                      key: const Key('fullscreen-total-recording-time'),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.displayMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        height: 1.1,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(height: 20),
                    _CockpitCard(
                      title: context.tr('Live heart rate'),
                      child: _LiveHeartRate(isDemo: widget.isDemo),
                    ),
                    const SizedBox(height: 12),
                    _CockpitCard(
                      title: context.tr('Protocol timer'),
                      child: _ProtocolTimer(
                        controller: timer,
                        isDemo: widget.isDemo,
                      ),
                    ),
                    const SizedBox(height: 12),
                    _CockpitCard(
                      title: context.tr('Event marks'),
                      child: _EventMarks(
                        controller: timer,
                        isDemo: widget.isDemo,
                      ),
                    ),
                    const SizedBox(height: 12),
                    _CockpitCard(
                      title: context.tr('Device status'),
                      child: _DeviceChecklist(
                        devices: health,
                        live: true,
                      ),
                    ),
                    if (context.watch<LabelProvider>().labelGroup
                        case final group?) ...[
                      const SizedBox(height: 12),
                      _CockpitCard(
                        title: context.tr('Current segment label'),
                        child: ActiveLabelBar(
                          labelGroup: group,
                          selectionEnabled: !_stopping,
                          showNoLabelOption: true,
                          monochrome: true,
                        ),
                      ),
                    ],
                    if (_error case final error?) ...[
                      const SizedBox(height: 12),
                      _InlineError(message: error),
                    ],
                    const SizedBox(height: 8),
                  ],
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: SizedBox(
                width: double.infinity,
                child: _HoldToStopButton(
                  key: const Key('fullscreen-stop-recording'),
                  stopping: _stopping,
                  onHoldComplete: _stopRecording,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

final _secondaryButtonStyle = OutlinedButton.styleFrom(
  minimumSize: const Size(48, 56),
);

/// Deliberate hold-to-stop control: a 1.5 s continuous press fills the bar
/// and stops the session — the hold itself is the confirmation, so no
/// follow-up dialog. Releasing early (or sliding off) resets the fill.
class _HoldToStopButton extends StatefulWidget {
  const _HoldToStopButton({
    super.key,
    required this.stopping,
    required this.onHoldComplete,
  });

  final bool stopping;
  final VoidCallback onHoldComplete;

  @override
  State<_HoldToStopButton> createState() => _HoldToStopButtonState();
}

class _HoldToStopButtonState extends State<_HoldToStopButton>
    with SingleTickerProviderStateMixin {
  static const _holdDuration = Duration(milliseconds: 1500);
  late final AnimationController _hold = AnimationController(
    vsync: this,
    duration: _holdDuration,
    reverseDuration: const Duration(milliseconds: 150),
  )..addStatusListener(_onHoldStatus);

  void _onHoldStatus(AnimationStatus status) {
    // animateTo(0) also ends with status "completed", so the fill level must
    // confirm a full hold — otherwise releasing early would stop the session.
    if (status == AnimationStatus.completed && _hold.value >= 1.0) {
      HapticFeedback.mediumImpact();
      widget.onHoldComplete();
    }
  }

  void _pressDown(TapDownDetails _) {
    if (widget.stopping) return;
    _hold.forward();
  }

  void _pressReleased() {
    if (widget.stopping || _hold.value >= 1.0) return;
    // reverse() settles in "dismissed"; animateTo(0) would settle in
    // "completed" and could masquerade as a finished hold.
    _hold.reverse();
  }

  @override
  void dispose() {
    _hold.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Semantics(
      button: true,
      label: context.tr('Hold to stop recording'),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: widget.stopping ? null : _pressDown,
        onTapUp: widget.stopping ? null : (_) => _pressReleased(),
        onTapCancel: widget.stopping ? null : _pressReleased,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: SizedBox(
            height: 58,
            child: AnimatedBuilder(
              animation: _hold,
              builder: (context, _) => Stack(
                fit: StackFit.expand,
                children: [
                  ColoredBox(color: colors.error),
                  if (_hold.value > 0)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: FractionallySizedBox(
                        widthFactor: _hold.value,
                        child: const ColoredBox(
                          color: Color(0x33FFFFFF),
                          child: SizedBox.expand(),
                        ),
                      ),
                    ),
                  Center(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (widget.stopping)
                          const SizedBox.square(
                            dimension: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        else
                          Icon(Icons.stop_rounded, color: colors.onError),
                        const SizedBox(width: 8),
                        Text(
                          context.tr(
                            widget.stopping
                                ? 'Finalizing recording…'
                                : 'Hold to stop recording',
                          ),
                          style: theme.textTheme.titleMedium?.copyWith(
                            color: colors.onError,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

ButtonStyle _primaryButtonStyle(BuildContext context) {
  return FilledButton.styleFrom(minimumSize: const Size(48, 56));
}

class _SessionHeader extends StatelessWidget {
  const _SessionHeader({
    required this.title,
    this.participantSummary,
    this.labelGroupName,
    this.isDemo = false,
    this.onClose,
    this.onMinimize,
    this.status,
    this.warning = false,
  });

  final String title;
  final String? participantSummary;
  final String? labelGroupName;
  final bool isDemo;
  final VoidCallback? onClose;
  final VoidCallback? onMinimize;
  final String? status;
  final bool warning;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (participantSummary != null ||
                  labelGroupName != null ||
                  isDemo)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    isDemo
                        ? context.tr('DEMO · SYNTHETIC')
                        : [participantSummary, labelGroupName]
                            .whereType<String>()
                            .join(' · '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (status case final status?)
          Padding(
            padding: const EdgeInsets.only(top: 4, left: 8),
            child: _StatusText(
              state: warning
                  ? CaptureDeviceReadinessState.warning
                  : CaptureDeviceReadinessState.ready,
              text: status,
            ),
          ),
        if (onMinimize case final minimize?)
          IconButton(
            key: const Key('cockpit-minimize'),
            tooltip: context.tr('Minimize — recording continues'),
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            onPressed: minimize,
            icon: const Icon(Icons.expand_more_rounded),
          ),
        if (onClose case final close?)
          IconButton(
            tooltip: context.tr('Cancel'),
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            onPressed: close,
            icon: const Icon(Icons.close_rounded),
          ),
      ],
    );
  }
}

class _StartupIndicator extends StatelessWidget {
  const _StartupIndicator({
    required this.secondsRemaining,
    required this.totalSeconds,
    required this.countdownDone,
    required this.allReady,
    required this.error,
  });

  final int secondsRemaining;
  final int totalSeconds;
  final bool countdownDone;
  final bool allReady;
  final bool error;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SizedBox.square(
      dimension: 156,
      child: Stack(
        alignment: Alignment.center,
        children: [
          SizedBox.square(
            dimension: 156,
            child: CircularProgressIndicator(
              value: countdownDone ? 1 : secondsRemaining / totalSeconds,
              strokeWidth: 7,
              color: error
                  ? colors.error
                  : allReady
                      ? _readyColor(context)
                      : colors.primary,
              backgroundColor: colors.surfaceContainerHighest,
            ),
          ),
          if (countdownDone)
            Icon(
              error
                  ? Icons.error_outline_rounded
                  : allReady
                      ? Icons.check_rounded
                      : Icons.hourglass_bottom_rounded,
              size: 64,
              color: error ? colors.error : colors.onSurface,
            )
          else
            Text(
              '$secondsRemaining',
              style: Theme.of(context).textTheme.displayLarge?.copyWith(
                fontWeight: FontWeight.w700,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
        ],
      ),
    );
  }
}

class _DeviceChecklist extends StatelessWidget {
  const _DeviceChecklist({required this.devices, this.live = false});

  final List<CaptureDeviceReadiness> devices;
  final bool live;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (devices.isEmpty) {
      return Text(
        context.tr('No external inputs requested'),
        textAlign: TextAlign.center,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < devices.length; i++) ...[
          if (i > 0) const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _ReadinessIcon(state: devices[i].state),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        context.tr(devices[i].name),
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        context.tr(devices[i].detail),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                _StatusText(
                  state: devices[i].state,
                  text: context.tr(
                    switch (devices[i].state) {
                      CaptureDeviceReadinessState.waiting => 'Waiting',
                      CaptureDeviceReadinessState.preparing =>
                        live ? 'Checking' : 'Preparing',
                      CaptureDeviceReadinessState.ready =>
                        live ? 'Normal' : 'Ready',
                      CaptureDeviceReadinessState.warning => 'Check data',
                      CaptureDeviceReadinessState.error => 'Attention',
                    },
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _ReadinessIcon extends StatelessWidget {
  const _ReadinessIcon({required this.state});
  final CaptureDeviceReadinessState state;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    if (state == CaptureDeviceReadinessState.preparing) {
      return const SizedBox.square(
        dimension: 24,
        child: Padding(
          padding: EdgeInsets.all(3),
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    final (icon, color) = switch (state) {
      CaptureDeviceReadinessState.waiting => (
          Icons.schedule_rounded,
          colors.onSurfaceVariant
        ),
      CaptureDeviceReadinessState.ready => (
          Icons.check_circle_rounded,
          _readyColor(context)
        ),
      CaptureDeviceReadinessState.warning => (
          Icons.warning_amber_rounded,
          _warningColor(context)
        ),
      CaptureDeviceReadinessState.error => (Icons.error_rounded, colors.error),
      CaptureDeviceReadinessState.preparing => (
          Icons.hourglass_bottom_rounded,
          colors.primary
        ),
    };
    return Icon(icon, size: 24, color: color);
  }
}

class _StatusText extends StatelessWidget {
  const _StatusText({required this.state, required this.text});
  final CaptureDeviceReadinessState state;
  final String text;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final color = switch (state) {
      CaptureDeviceReadinessState.ready => _readyColor(context),
      CaptureDeviceReadinessState.warning => _warningColor(context),
      CaptureDeviceReadinessState.error => colors.error,
      _ => colors.onSurfaceVariant,
    };
    return Text(
      text,
      style: Theme.of(context).textTheme.labelMedium?.copyWith(
            color: color,
            fontWeight: FontWeight.w700,
          ),
    );
  }
}

class _CockpitCard extends StatelessWidget {
  const _CockpitCard({required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
          ),
          const SizedBox(height: 12),
          child,
        ],
      ),
    );
  }
}

/// Resolves the single heart-rate source for the cockpit: the synthetic
/// DEMO-H10 stream in demo replay, the live Polar SDK otherwise. Every HR
/// readout on this screen (dial, zone label, protocol target line) must use
/// this so they can never disagree.
int? _cockpitBpm(SensorRecorderProvider recorder, {required bool isDemo}) {
  if (!isDemo) return recorder.polarSdk.bpm;
  for (final stream in recorder.captureTelemetry.streams.values) {
    if (stream.device == 'DEMO-H10' && stream.sensor == 'HR') {
      return stream.latest?.round();
    }
  }
  return null;
}

class _LiveHeartRate extends StatelessWidget {
  const _LiveHeartRate({required this.isDemo});
  final bool isDemo;

  @override
  Widget build(BuildContext context) {
    final recorder = context.watch<SensorRecorderProvider>();
    final bpm = _cockpitBpm(recorder, isDemo: isDemo);
    final maximum = recorder.researchParticipant?.estimatedHrmaxBpm;
    final fraction = maximum == null || bpm == null ? null : bpm / maximum;
    final zone = maximum == null || bpm == null
        ? null
        : PolarHeartRateStats.zoneForBpm(bpm, maximum);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    // The cockpit dial intentionally matches the Live Data summary: same zone
    // colors, same zone label, same thresholds.
    return Column(
      children: [
        PolarHeartRateDial(
          bpm: bpm,
          fractionOfMaximum: fraction,
          currentZone: zone,
          zoneColors: PolarHeartRateDial.zoneColorsFor(theme.brightness),
          zoneLabel: PolarHeartRateDial.zoneLabelFor(
            bpm: bpm,
            zone: zone,
            maximumBpm: maximum,
          ),
          hasMaximum: maximum != null,
        ),
        if (zone != null)
          Text(
            context.trFormat('Current zone: Z{zone}', {'zone': zone}),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
      ],
    );
  }
}

class _ProtocolTimer extends StatelessWidget {
  const _ProtocolTimer({required this.controller, required this.isDemo});
  final CaptureTimerController controller;
  final bool isDemo;

  @override
  Widget build(BuildContext context) {
    final active = controller.activeSegment;
    if (active == null) {
      return _buildIdle(context);
    }
    return active.kind == CaptureTimerSegmentKind.targetHeartRate
        ? _buildActiveTarget(context, controller.segmentElapsed)
        : _buildActiveRecovery(context, controller.segmentElapsed);
  }

  /// Idle state: the 80% HRmax target line plus the two manual timers.
  Widget _buildIdle(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final recorder = context.watch<SensorRecorderProvider>();
    final hrmax = recorder.researchParticipant?.estimatedHrmaxBpm;
    final threshold = hrmax == null ? null : (hrmax * 0.8).round();
    final bpm = _cockpitBpm(recorder, isDemo: isDemo);
    final targetReached =
        threshold != null && bpm != null && bpm >= threshold;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (threshold != null) ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: targetReached
                  ? AppTheme.instrumentReady.withValues(alpha: 0.12)
                  : colors.surfaceContainerHighest.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                Icon(
                  targetReached
                      ? Icons.check_circle_outline
                      : Icons.flag_outlined,
                  size: 20,
                  color: targetReached
                      ? AppTheme.instrumentReady
                      : colors.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    context.trFormat(
                      'Target line ≥ {threshold} bpm (80% HRmax) · now {now}',
                      {
                        'threshold': threshold,
                        'now': bpm?.toString() ?? '—',
                      },
                    ),
                    style: theme.textTheme.bodyMedium,
                  ),
                ),
              ],
            ),
          ),
          if (targetReached)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                context.tr('Target reached — start the hold timer'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: AppTheme.instrumentReady,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          const SizedBox(height: 12),
        ],
        LayoutBuilder(
          builder: (context, constraints) {
            final targetButton = FilledButton.icon(
              key: const Key('fullscreen-target-hr-segment'),
              style: _primaryButtonStyle(context),
              onPressed: () => controller.startSegment(
                CaptureTimerSegmentKind.targetHeartRate,
              ),
              icon: const Icon(Icons.favorite_outline_rounded),
              label: Text(context.tr('Start target-HR timer')),
            );
            final recoveryButton = OutlinedButton.icon(
              key: const Key('fullscreen-recovery-segment'),
              style: _secondaryButtonStyle,
              onPressed: () => controller.startSegment(
                CaptureTimerSegmentKind.recovery,
              ),
              icon: const Icon(Icons.restart_alt_rounded),
              label: Text(context.tr('Start recovery timer')),
            );
            if (constraints.maxWidth < 460) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  targetButton,
                  const SizedBox(height: 12),
                  recoveryButton,
                ],
              );
            }
            return Row(
              children: [
                Expanded(child: targetButton),
                const SizedBox(width: 12),
                Expanded(child: recoveryButton),
              ],
            );
          },
        ),
        const SizedBox(height: 8),
        Text(
          context.tr(
            'Target HR: tap once HR stays ≥80% HRmax; keep it 4–6 min. Recovery: tap when the subject rests; marks at 5/10/15 min.',
          ),
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
        if (controller.completedSegments.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              context.trFormat(
                'Completed segments: {count}',
                {'count': controller.completedSegments.length},
              ),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
          ),
      ],
    );
  }

  /// Active target-HR hold: a timeline with the 4–6 min maintenance window
  /// highlighted, tick marks at 4 and 6 min, and a playhead at "now".
  Widget _buildActiveTarget(BuildContext context, Duration elapsed) {
    final theme = Theme.of(context);
    const windowStart = Duration(minutes: 4);
    const windowEnd = Duration(minutes: 6);
    const axisEnd = Duration(minutes: 7);
    final inWindow = elapsed >= windowStart && elapsed < windowEnd;
    final complete = elapsed >= windowEnd;
    final accent =
        inWindow || complete ? _readyColor(context) : _warningColor(context);
    final guidance = complete
        ? context.tr('6 min reached — hold complete')
        : inWindow
            ? context.trFormat(
                'In the 4–6 min window · {time} to 6 min',
                {'time': CaptureTimerController.formatDuration(windowEnd - elapsed)},
              )
            : context.trFormat(
                'Hold window opens in {time} (4 min)',
                {'time': CaptureTimerController.formatDuration(windowStart - elapsed)},
              );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          context.tr('Target-HR hold timer'),
          textAlign: TextAlign.center,
          style: theme.textTheme.titleMedium,
        ),
        const SizedBox(height: 4),
        Text(
          CaptureTimerController.formatDuration(elapsed),
          key: const Key('fullscreen-segment-elapsed'),
          textAlign: TextAlign.center,
          style: theme.textTheme.headlineMedium?.copyWith(
            fontWeight: FontWeight.w700,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: 10),
        _SegmentTimeline(
          key: const Key('segment-timeline'),
          elapsed: elapsed,
          total: axisEnd,
          accent: accent,
          window: (windowStart, windowEnd),
          ticks: const [
            (at: windowStart, minute: 4),
            (at: windowEnd, minute: 6),
          ],
        ),
        const SizedBox(height: 10),
        Text(
          guidance,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium,
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          key: const Key('fullscreen-finish-segment'),
          style: _secondaryButtonStyle,
          onPressed: controller.finishSegment,
          icon: const Icon(Icons.flag_outlined),
          label: Text(context.tr('Finish target timer')),
        ),
      ],
    );
  }

  /// Active recovery: a timeline to 15+ min with ticks at 5/10/15 — the
  /// same marks the protocol asks for, at their real positions in time.
  Widget _buildActiveRecovery(BuildContext context, Duration elapsed) {
    final theme = Theme.of(context);
    final milestones = CaptureTimerSegmentKind.recovery.milestones;
    final nextIndex = milestones.indexWhere(
      (minute) => elapsed < Duration(minutes: minute),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          context.tr('Recovery timer'),
          textAlign: TextAlign.center,
          style: theme.textTheme.titleMedium,
        ),
        const SizedBox(height: 4),
        Text(
          CaptureTimerController.formatDuration(elapsed),
          key: const Key('fullscreen-segment-elapsed'),
          textAlign: TextAlign.center,
          style: theme.textTheme.headlineMedium?.copyWith(
            fontWeight: FontWeight.w700,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: 10),
        _SegmentTimeline(
          key: const Key('segment-timeline'),
          elapsed: elapsed,
          total: const Duration(minutes: 16),
          accent: _readyColor(context),
          ticks: [
            for (final minute in milestones)
              (at: Duration(minutes: minute), minute: minute),
          ],
        ),
        const SizedBox(height: 10),
        Text(
          nextIndex == -1
              ? context.tr('All marks reached (5/10/15 min)')
              : context.trFormat(
                  'Next mark {minute} min in {time}',
                  {
                    'minute': milestones[nextIndex],
                    'time': CaptureTimerController.formatDuration(
                      Duration(minutes: milestones[nextIndex]) - elapsed,
                    ),
                  },
                ),
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: nextIndex == -1 ? _readyColor(context) : null,
          ),
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          key: const Key('fullscreen-finish-segment'),
          style: _secondaryButtonStyle,
          onPressed: controller.finishSegment,
          icon: const Icon(Icons.flag_outlined),
          label: Text(context.tr('Finish recovery timer')),
        ),
      ],
    );
  }
}

/// Horizontal protocol timeline: base track, elapsed fill, an optional
/// highlighted window band, labelled tick marks, and a playhead at "now".
/// All positions are true fractions of [total], so the operator can see at
/// a glance how far into the protocol the subject is.
class _SegmentTimeline extends StatelessWidget {
  const _SegmentTimeline({
    super.key,
    required this.elapsed,
    required this.total,
    required this.accent,
    required this.ticks,
    this.window,
  });

  final Duration elapsed;
  final Duration total;
  final Color accent;
  final List<({Duration at, int minute})> ticks;
  final (Duration, Duration)? window;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final theme = Theme.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        // Side padding keeps edge tick labels and the playhead on-screen.
        const sidePad = 26.0;
        final width = math.max(0.0, constraints.maxWidth - 2 * sidePad);
        double f(Duration d) =>
            (d.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0);
        final elapsedF = f(elapsed);
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: sidePad),
          child: SizedBox(
            height: 46,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned(
                  left: 0,
                  right: 0,
                  top: 9,
                  child: Container(
                    height: 6,
                    decoration: BoxDecoration(
                      color: colors.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                ),
                if (window case (final start, final end))
                  Positioned(
                    left: f(start) * width,
                    width: (f(end) - f(start)) * width,
                    top: 9,
                    child: Container(
                      height: 6,
                      decoration: BoxDecoration(
                        color: _readyColor(context).withValues(alpha: 0.35),
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ),
                Positioned(
                  left: 0,
                  top: 9,
                  child: Container(
                    width: elapsedF * width,
                    height: 6,
                    decoration: BoxDecoration(
                      color: accent,
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                ),
                for (final tick in ticks) ...[
                  Positioned(
                    left: f(tick.at) * width - 1,
                    top: 5,
                    child: Container(
                      width: 2,
                      height: 14,
                      color: elapsed >= tick.at
                          ? _readyColor(context)
                          : colors.onSurfaceVariant,
                    ),
                  ),
                  Positioned(
                    left: f(tick.at) * width - 26,
                    top: 24,
                    child: SizedBox(
                      width: 52,
                      child: Text(
                        context.trFormat(
                          '{minute} min',
                          {'minute': tick.minute},
                        ),
                        textAlign: TextAlign.center,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: elapsed >= tick.at
                              ? _readyColor(context)
                              : colors.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
                Positioned(
                  left: elapsedF * width - 8,
                  top: 5,
                  child: Container(
                    width: 16,
                    height: 16,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: colors.surface,
                      border: Border.all(color: accent, width: 3.5),
                    ),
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

/// Quick one-tap event marks written as timeline-aligned clock anchors.
/// The list is operator-maintained via [EventMarkProvider]: the built-ins
/// can be removed, and custom marks added, from the manage sheet.
class _EventMarks extends StatelessWidget {
  const _EventMarks({required this.controller, required this.isDemo});

  final CaptureTimerController controller;
  final bool isDemo;

  static const _builtinIcons = <String, IconData>{
    'exercise_start': Icons.directions_run_rounded,
    'exercise_end': Icons.airline_seat_recline_normal_rounded,
    'auscultation': Icons.hearing_rounded,
    'cough': Icons.sick_outlined,
    'wheeze': Icons.air_rounded,
    'dyspnea': Icons.monitor_heart_outlined,
    'device_adjust': Icons.build_circle_outlined,
  };

  static IconData iconFor(EventMark mark) =>
      _builtinIcons[mark.id] ?? Icons.label_outline_rounded;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final marks = context.watch<EventMarkProvider>().marks;
    final lastId = controller.lastMarkId;
    final lastAt = controller.lastMarkAt;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final mark in marks)
              ActionChip(
                key: Key('event-mark-${mark.id}'),
                avatar: Icon(iconFor(mark), size: 18),
                label: Text(
                  mark.builtin ? context.tr(mark.label) : mark.label,
                ),
                onPressed: () => controller.recordMark(mark.id),
              ),
            ActionChip(
              key: const Key('event-marks-manage'),
              avatar: const Icon(Icons.tune_rounded, size: 18),
              label: Text(context.tr('Manage marks')),
              onPressed: () => _showManager(context),
            ),
          ],
        ),
        if (lastId != null && lastAt != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              context.trFormat(
                'Last mark: {label} · {time}',
                {
                  'label':
                      context.read<EventMarkProvider>().displayLabel(context, lastId),
                  'time': CaptureTimerController.formatDuration(lastAt),
                },
              ),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
  }

  void _showManager(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(sheetContext).viewInsets.bottom,
        ),
        child: const _EventMarkManager(),
      ),
    );
  }
}

/// Bottom sheet to maintain the cockpit event marks: delete any mark, add
/// custom ones, or restore the study defaults. Changes persist immediately.
class _EventMarkManager extends StatefulWidget {
  const _EventMarkManager();

  @override
  State<_EventMarkManager> createState() => _EventMarkManagerState();
}

class _EventMarkManagerState extends State<_EventMarkManager> {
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
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: marks.length,
                  itemBuilder: (context, index) {
                    final mark = marks[index];
                    return ListTile(
                      key: Key('event-mark-row-${mark.id}'),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(_EventMarks.iconFor(mark)),
                      title: Text(
                        mark.builtin ? context.tr(mark.label) : mark.label,
                      ),
                      trailing: IconButton(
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

class _InlineError extends StatelessWidget {
  const _InlineError({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.errorContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline_rounded, color: colors.onErrorContainer),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: colors.onErrorContainer,
                  ),
            ),
          ),
        ],
      ),
    );
  }
}

Color _readyColor(BuildContext context) => AppTheme.instrumentReady;

Color _warningColor(BuildContext context) => AppTheme.instrumentWarning;
