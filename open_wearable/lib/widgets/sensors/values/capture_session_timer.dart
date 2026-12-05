import 'package:flutter/material.dart';
import 'package:open_wearable/l10n/app_l10n.dart';
import 'package:open_wearable/view_models/capture_timer_controller.dart';

/// On-screen recording and sub-timers for pacing a protocol.
///
/// This is deliberately session-only UI state. It does not annotate or modify
/// the formal recording, its timestamps, or any exported files.
class CaptureSessionTimer extends StatefulWidget {
  const CaptureSessionTimer({
    super.key,
    required this.recording,
    required this.recordingStart,
    required this.sessionElapsed,
    this.clock = _systemClock,
    this.embedded = false,
    this.controller,
    this.headerLeading,
    this.headerTrailing,
    this.bottomSection,
    this.footerText,
  });

  final bool recording;
  final DateTime? recordingStart;
  final Duration? Function() sessionElapsed;
  final DateTime Function() clock;
  final bool embedded;
  final CaptureTimerController? controller;
  final Widget? headerLeading;
  final Widget? headerTrailing;
  final Widget? bottomSection;
  final String? footerText;

  static String formatDuration(Duration duration) =>
      CaptureTimerController.formatDuration(duration);

  @override
  State<CaptureSessionTimer> createState() => _CaptureSessionTimerState();
}

DateTime _systemClock() => DateTime.now();

class _CaptureSessionTimerState extends State<CaptureSessionTimer> {
  CaptureTimerController? _ownedController;

  CaptureTimerController get _controller =>
      widget.controller ?? _ownedController!;

  @override
  void initState() {
    super.initState();
    if (widget.controller == null) {
      _ownedController = CaptureTimerController(clock: widget.clock);
      _syncOwnedController(notify: false);
    }
  }

  @override
  void didUpdateWidget(covariant CaptureSessionTimer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller != null && _ownedController != null) {
      _ownedController?.dispose();
      _ownedController = null;
    } else if (widget.controller == null && _ownedController == null) {
      _ownedController = CaptureTimerController(clock: widget.clock);
    }
    if (widget.controller == null) {
      _syncOwnedController(notify: false);
    }
  }

  void _syncOwnedController({required bool notify}) {
    _ownedController?.syncRecording(
      recording: widget.recording,
      recordingStart: widget.recordingStart,
      sessionElapsed: widget.sessionElapsed,
      notify: notify,
    );
  }

  @override
  void dispose() {
    _ownedController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        if (!_controller.isRecording) return const SizedBox.shrink();

        final theme = Theme.of(context);
        final colors = theme.colorScheme;
        final active = _controller.activeSegment;
        final clockStyle = theme.textTheme.headlineSmall?.copyWith(
          fontWeight: FontWeight.w700,
          fontFeatures: const [FontFeature.tabularFigures()],
        );

        final content = Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  widget.headerLeading ??
                      Icon(
                        Icons.timer_outlined,
                        size: 20,
                        color: colors.primary,
                      ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      context.tr('Session timer'),
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Text(
                    context.tr('Recording'),
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: colors.error,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (widget.headerTrailing != null) ...[
                    const SizedBox(width: 4),
                    widget.headerTrailing!,
                  ],
                ],
              ),
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: _TimeColumn(
                      label: context.tr('TOTAL RECORDING'),
                      value: CaptureSessionTimer.formatDuration(
                        _controller.elapsed,
                      ),
                      valueKey: const Key('capture-total-elapsed'),
                      style: clockStyle,
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: active == null
                        ? _TimeColumn(
                            label: context.tr('SUB-TIMER'),
                            value: context.tr('Not started'),
                            style: theme.textTheme.titleMedium,
                          )
                        : _TimeColumn(
                            label: context.tr(active.kind.label).toUpperCase(),
                            value: CaptureSessionTimer.formatDuration(
                              _controller.segmentElapsed,
                            ),
                            valueKey: const Key('capture-segment-elapsed'),
                            style: clockStyle?.copyWith(color: colors.primary),
                          ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (active == null)
                _SegmentStartButtons(onStart: _controller.startSegment)
              else ...[
                Text(
                  CaptureTimerController.milestoneGuidance(
                    context,
                    active.kind,
                    _controller.segmentElapsed,
                  ),
                  key: const Key('segment-milestone-guidance'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final minute in active.kind.milestones)
                      _MilestoneMark(
                        minutes: minute,
                        reached: _controller.segmentElapsed >=
                            Duration(minutes: minute),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: OutlinedButton.icon(
                    key: const Key('end-segment'),
                    onPressed: _controller.finishSegment,
                    icon: const Icon(Icons.stop_circle_outlined),
                    label: Text(context.tr('End sub-timer')),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                  ),
                ),
              ],
              if (_controller.completedSegments.isNotEmpty)
                ExpansionTile(
                  key: const PageStorageKey('capture-completed-segments'),
                  tilePadding: EdgeInsets.zero,
                  title: Text(
                    context.trFormat(
                      'Completed sub-timers ({count})',
                      {'count': _controller.completedSegments.length},
                    ),
                  ),
                  children: [
                    for (final segment in _controller.completedSegments.reversed)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.flag_outlined),
                        title: Text(
                          '${segment.number}. ${context.tr(segment.kind.label)} · '
                          '${CaptureSessionTimer.formatDuration(segment.duration)}',
                        ),
                        subtitle: Text(
                          context.trFormat(
                            'Started at {time} total time',
                            {
                              'time': CaptureSessionTimer.formatDuration(
                                segment.startedAt,
                              ),
                            },
                          ),
                        ),
                      ),
                  ],
                ),
              if (widget.bottomSection != null) ...[
                const SizedBox(height: 8),
                Divider(height: 1, color: colors.outlineVariant),
                const SizedBox(height: 10),
                widget.bottomSection!,
              ],
              const SizedBox(height: 6),
              Text(
                widget.footerText ??
                    context.tr('Timing guide only; recorded data is unchanged.'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        );

        if (widget.embedded) {
          return content;
        }

        return Card(
          margin: EdgeInsets.zero,
          color: colors.surfaceContainerLow,
          child: content,
        );
      },
    );
  }
}

class _TimeColumn extends StatelessWidget {
  const _TimeColumn({
    required this.label,
    required this.value,
    required this.style,
    this.valueKey,
  });

  final String label;
  final String value;
  final TextStyle? style;
  final Key? valueKey;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: Theme.of(context).textTheme.labelSmall),
        const SizedBox(height: 4),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            value,
            key: valueKey,
            style: style?.copyWith(
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}

class _SegmentStartButtons extends StatelessWidget {
  const _SegmentStartButtons({required this.onStart});

  final ValueChanged<CaptureTimerSegmentKind> onStart;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth >= 280
            ? (constraints.maxWidth - 8) / 2
            : constraints.maxWidth;
        return Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            SizedBox(
              width: width,
              child: FilledButton.icon(
                key: const Key('start-target-hr-segment'),
                onPressed: () =>
                    onStart(CaptureTimerSegmentKind.targetHeartRate),
                icon: const Icon(Icons.favorite_outline),
                style: FilledButton.styleFrom(
                  minimumSize: const Size(48, 56),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                label: const _StartButtonLabel(
                  title: 'Target HR',
                  subtitle: '4–6 min',
                ),
              ),
            ),
            SizedBox(
              width: width,
              child: OutlinedButton.icon(
                key: const Key('start-recovery-segment'),
                onPressed: () => onStart(CaptureTimerSegmentKind.recovery),
                icon: const Icon(Icons.timelapse_outlined),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(48, 56),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                label: const _StartButtonLabel(
                  title: 'Recovery',
                  subtitle: '5 / 10 / 15 min',
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _StartButtonLabel extends StatelessWidget {
  const _StartButtonLabel({required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            context.tr(title),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          Text(
            context.tr(subtitle),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.labelSmall,
          ),
        ],
      ),
    );
  }
}

class _MilestoneMark extends StatelessWidget {
  const _MilestoneMark({required this.minutes, required this.reached});

  final int minutes;
  final bool reached;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      key: Key('segment-milestone-$minutes'),
      label: context.trFormat(
        '{minutes} minute mark {state}',
        {
          'minutes': minutes,
          'state': context.tr(reached ? 'reached' : 'not reached'),
        },
      ),
      excludeSemantics: true,
      child: Chip(
        visualDensity: VisualDensity.compact,
        avatar: Icon(
          reached ? Icons.check_circle : Icons.radio_button_unchecked,
          size: 18,
          color: reached ? colors.primary : colors.onSurfaceVariant,
        ),
        label: Text(
          context.trFormat('{minutes} min', {'minutes': minutes}),
        ),
        side: BorderSide(
          color: reached ? colors.primary : colors.outlineVariant,
        ),
      ),
    );
  }
}
