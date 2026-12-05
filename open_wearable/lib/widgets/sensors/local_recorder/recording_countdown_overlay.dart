import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:open_wearable/l10n/app_l10n.dart';

/// Full-screen 3-2-1 clinical countdown and device startup overlay.
///
/// Gives clinicians and participants an unmistakable visual buffer legible from
/// across the test room, with one-tap Cancel (leaving visits and files
/// untouched) and Start Now controls. Once the countdown finishes, the same
/// overlay smoothly transitions into the hardware startup phase until recording
/// is active.
Future<void> showRecordingCountdownOverlay({
  required BuildContext context,
  required Future<void> Function() onCommitRecording,
  int totalSeconds = 3,
  String? participantSummary,
  String? labelGroupName,
  bool isDemo = false,
}) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: false,
    barrierLabel: context.tr('Get ready to record'),
    barrierColor: Colors.transparent,
    transitionDuration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 200),
    pageBuilder: (dialogContext, _, __) => RecordingCountdownScreen(
      totalSeconds: totalSeconds,
      participantSummary: participantSummary,
      labelGroupName: labelGroupName,
      isDemo: isDemo,
      onCommitRecording: onCommitRecording,
    ),
    transitionBuilder: (dialogContext, animation, _, child) {
      if (MediaQuery.disableAnimationsOf(dialogContext)) {
        return child;
      }
      return FadeTransition(
        opacity: CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
        child: child,
      );
    },
  );
}

class RecordingCountdownScreen extends StatefulWidget {
  const RecordingCountdownScreen({
    super.key,
    required this.onCommitRecording,
    this.totalSeconds = 3,
    this.participantSummary,
    this.labelGroupName,
    this.isDemo = false,
  });

  final Future<void> Function() onCommitRecording;
  final int totalSeconds;
  final String? participantSummary;
  final String? labelGroupName;
  final bool isDemo;

  @override
  State<RecordingCountdownScreen> createState() =>
      _RecordingCountdownScreenState();
}

class _RecordingCountdownScreenState extends State<RecordingCountdownScreen>
    with SingleTickerProviderStateMixin {
  late int _secondsRemaining;
  late final AnimationController _ringController;
  Timer? _timer;
  bool _startingDevices = false;

  @override
  void initState() {
    super.initState();
    _secondsRemaining = math.max(1, widget.totalSeconds);
    _ringController = AnimationController(
      vsync: this,
      duration: Duration(seconds: _secondsRemaining),
    );
    HapticFeedback.selectionClick();
    _ringController.forward();
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted || _startingDevices) {
        timer.cancel();
        return;
      }
      final next = _secondsRemaining - 1;
      if (next <= 0) {
        timer.cancel();
        _commitNow();
      } else {
        HapticFeedback.selectionClick();
        setState(() => _secondsRemaining = next);
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _ringController.dispose();
    super.dispose();
  }

  Future<void> _commitNow() async {
    if (_startingDevices || !mounted) return;
    _timer?.cancel();
    _ringController.stop();
    setState(() => _startingDevices = true);
    try {
      await widget.onCommitRecording();
    } finally {
      if (mounted) {
        Navigator.of(context).pop();
      }
    }
  }

  void _cancel() {
    if (_startingDevices || !mounted) return;
    _timer?.cancel();
    _ringController.stop();
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final size = MediaQuery.sizeOf(context);
    final isCompactHeight = size.height < 520;
    final ringSize = isCompactHeight ? 152.0 : 216.0;

    return PopScope(
      canPop: !_startingDevices,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_startingDevices) {
          _cancel();
        }
      },
      child: Material(
        key: const Key('fullscreen-recording-countdown'),
        color: colors.surface,
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: isCompactHeight ? 12 : 24,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _TopContextBar(
                      participantSummary: widget.participantSummary,
                      labelGroupName: widget.labelGroupName,
                      isDemo: widget.isDemo,
                      startingDevices: _startingDevices,
                      onClose: _startingDevices ? null : _cancel,
                    ),
                    Expanded(
                      child: Center(
                        child: SingleChildScrollView(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _CountdownRing(
                                size: ringSize,
                                startingDevices: _startingDevices,
                                secondsRemaining: _secondsRemaining,
                                totalSeconds: math.max(1, widget.totalSeconds),
                                ringAnimation: _ringController,
                                reduceMotion: reduceMotion,
                              ),
                              SizedBox(height: isCompactHeight ? 16 : 28),
                              Semantics(
                                liveRegion: true,
                                child: Text(
                                  context.tr(
                                    _startingDevices
                                        ? 'Starting devices…'
                                        : 'Get ready to record',
                                  ),
                                  textAlign: TextAlign.center,
                                  style: (isCompactHeight
                                          ? theme.textTheme.titleLarge
                                          : theme.textTheme.headlineSmall)
                                      ?.copyWith(fontWeight: FontWeight.w800),
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                context.tr(
                                  _startingDevices
                                      ? 'Syncing device clocks and initializing storage.'
                                      : 'Prepare participant; sensors start when the countdown finishes.',
                                ),
                                textAlign: TextAlign.center,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    SizedBox(height: isCompactHeight ? 12 : 20),
                    if (!_startingDevices)
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              key: const Key('fullscreen-countdown-cancel'),
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size(48, 54),
                              ),
                              onPressed: _cancel,
                              child: Text(context.tr('Cancel')),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: FilledButton.icon(
                              key: const Key('fullscreen-countdown-start-now'),
                              style: FilledButton.styleFrom(
                                minimumSize: const Size(48, 54),
                              ),
                              onPressed: _commitNow,
                              icon: const Icon(Icons.play_arrow_rounded),
                              label: Text(context.tr('Start Now')),
                            ),
                          ),
                        ],
                      )
                    else
                      SizedBox(
                        height: 54,
                        child: Center(
                          child: Text(
                            context.tr('Starting…'),
                            style: theme.textTheme.labelLarge?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TopContextBar extends StatelessWidget {
  const _TopContextBar({
    required this.participantSummary,
    required this.labelGroupName,
    required this.isDemo,
    required this.startingDevices,
    required this.onClose,
  });

  final String? participantSummary;
  final String? labelGroupName;
  final bool isDemo;
  final bool startingDevices;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (isDemo)
                _MetaPill(
                  icon: Icons.science_outlined,
                  label: context.tr('DEMO · SYNTHETIC'),
                  background: colors.secondaryContainer,
                  foreground: colors.onSecondaryContainer,
                )
              else if (participantSummary != null)
                _MetaPill(
                  icon: Icons.badge_outlined,
                  label: participantSummary!,
                  background: colors.surfaceContainerHighest,
                  foreground: colors.onSurface,
                ),
              if (labelGroupName != null)
                _MetaPill(
                  icon: Icons.label_outline,
                  label: labelGroupName!,
                  background: colors.primaryContainer.withValues(alpha: 0.7),
                  foreground: colors.onPrimaryContainer,
                ),
            ],
          ),
        ),
        if (!startingDevices)
          IconButton(
            tooltip: context.tr('Cancel'),
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            onPressed: onClose,
            icon: const Icon(Icons.close_rounded),
          ),
      ],
    );
  }
}

class _MetaPill extends StatelessWidget {
  const _MetaPill({
    required this.icon,
    required this.label,
    required this.background,
    required this.foreground,
  });

  final IconData icon;
  final String label;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ExcludeSemantics(
            child: Icon(icon, size: 16, color: foreground),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: foreground,
                    fontWeight: FontWeight.w700,
                  ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CountdownRing extends StatelessWidget {
  const _CountdownRing({
    required this.size,
    required this.startingDevices,
    required this.secondsRemaining,
    required this.totalSeconds,
    required this.ringAnimation,
    required this.reduceMotion,
  });

  final double size;
  final bool startingDevices;
  final int secondsRemaining;
  final int totalSeconds;
  final Animation<double> ringAnimation;
  final bool reduceMotion;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (startingDevices)
            SizedBox(
              width: size - 16,
              height: size - 16,
              child: CircularProgressIndicator(
                strokeWidth: 7,
                color: colors.primary,
                backgroundColor: colors.outlineVariant.withValues(alpha: 0.35),
              ),
            )
          else
            AnimatedBuilder(
              animation: ringAnimation,
              builder: (context, _) {
                final remainingFraction = reduceMotion
                    ? (secondsRemaining / totalSeconds).clamp(0.0, 1.0)
                    : (1.0 - ringAnimation.value).clamp(0.0, 1.0);
                return CustomPaint(
                  size: Size.square(size),
                  painter: _CountdownRingPainter(
                    progress: remainingFraction,
                    trackColor: colors.outlineVariant.withValues(alpha: 0.32),
                    progressColor: colors.primary,
                    glowColor: colors.primaryContainer.withValues(alpha: 0.45),
                  ),
                );
              },
            ),
          if (startingDevices)
            Icon(
              Icons.sensors_rounded,
              size: size * 0.28,
              color: colors.primary,
            )
          else
            Semantics(
              label: context.trFormat(
                'Starting in {seconds} s',
                {'seconds': secondsRemaining},
              ),
              excludeSemantics: true,
              child: Text(
                '$secondsRemaining',
                key: const Key('fullscreen-countdown-digit'),
                style: TextStyle(
                  fontSize: size * 0.42,
                  fontWeight: FontWeight.w800,
                  height: 1.0,
                  color: colors.primary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _CountdownRingPainter extends CustomPainter {
  const _CountdownRingPainter({
    required this.progress,
    required this.trackColor,
    required this.progressColor,
    required this.glowColor,
  });

  final double progress;
  final Color trackColor;
  final Color progressColor;
  final Color glowColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2 - 12;
    if (radius <= 0) return;

    canvas.drawCircle(
      center,
      radius - 6,
      Paint()..color = glowColor,
    );
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 8
        ..color = trackColor,
    );
    if (progress <= 0) return;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -math.pi / 2,
      math.pi * 2 * progress,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 8
        ..strokeCap = StrokeCap.round
        ..color = progressColor,
    );
  }

  @override
  bool shouldRepaint(covariant _CountdownRingPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.trackColor != trackColor ||
      oldDelegate.progressColor != progressColor ||
      oldDelegate.glowColor != glowColor;
}
