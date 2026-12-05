import 'package:flutter/material.dart';
import 'package:open_wearable/l10n/app_l10n.dart';
import 'package:open_wearable/models/labels/label.dart';
import 'package:open_wearable/models/labels/label_group.dart';
import 'package:open_wearable/models/polar_heart_rate_stats.dart';
import 'package:open_wearable/models/polar_sdk_controller.dart';
import 'package:open_wearable/view_models/capture_timer_controller.dart';
import 'package:open_wearable/view_models/label_group_provider.dart';
import 'package:open_wearable/view_models/label_provider.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:open_wearable/widgets/recording_activity_indicator.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/labels/active_label_bar.dart';
import 'package:open_wearable/widgets/sensors/values/polar_heart_rate_summary.dart';
import 'package:provider/provider.dart';

/// Cross-tab floating clinical capture cockpit.
///
/// Combines live Polar H10 heart-rate telemetry (5-zone dial + %HRmax),
/// protocol pacing sub-timers (Target HR 4–6 min & Recovery 5/10/15 min with
/// visual milestone progress), and live CSV segment labels into one unified
/// floating panel above the bottom navigation bar.
class FloatingCaptureDock extends StatelessWidget {
  const FloatingCaptureDock({super.key});

  /// Reserve height used by scrollable tabs while the floating bar is visible.
  static const double collapsedClearance = 84;

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<CaptureTimerController?>();
    if (controller == null || !controller.isRecording) {
      return const SizedBox.shrink();
    }

    final recorder = context.watch<SensorRecorderProvider?>();
    final polar = recorder?.polarSdk;
    final maximumBpm = recorder?.researchParticipant?.estimatedHrmaxBpm;
    final labelGroup =
        context.watch<LabelGroupProvider?>()?.selectedLabelGroup;
    final activeLabel = context.watch<LabelProvider?>()?.activeLabel;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    Widget buildWithPolar(BuildContext context) {
      final hrSnapshot = _LiveHeartRateSnapshot.fromPolar(
        polar: polar,
        maximumBpm: maximumBpm,
      );
      final dockContent = controller.isExpanded
          ? _ExpandedCaptureCockpit(
              key: const Key('floating-capture-dock-expanded'),
              controller: controller,
              heartRate: hrSnapshot,
              labelGroup: labelGroup,
            )
          : _CollapsedCapturePill(
              key: const Key('floating-capture-dock-collapsed'),
              controller: controller,
              heartRate: hrSnapshot,
              activeLabel: activeLabel,
            );

      return SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: Align(
            alignment: Alignment.bottomCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 540),
              child: reduceMotion
                  ? dockContent
                  : AnimatedSize(
                      duration: const Duration(milliseconds: 220),
                      curve: Curves.easeOutCubic,
                      alignment: Alignment.bottomCenter,
                      child: AnimatedSwitcher(
                        duration: const Duration(milliseconds: 180),
                        switchInCurve: Curves.easeOutCubic,
                        switchOutCurve: Curves.easeInCubic,
                        child: dockContent,
                      ),
                    ),
            ),
          ),
        ),
      );
    }

    if (polar == null) {
      return buildWithPolar(context);
    }
    return ListenableBuilder(
      listenable: polar,
      builder: (context, _) => buildWithPolar(context),
    );
  }
}

class _LiveHeartRateSnapshot {
  const _LiveHeartRateSnapshot({
    required this.available,
    required this.bpm,
    required this.maximumBpm,
    required this.currentZone,
    required this.fractionOfMaximum,
    required this.zoneLabel,
    required this.statusMessage,
  });

  final bool available;
  final int? bpm;
  final int? maximumBpm;
  final int? currentZone;
  final double? fractionOfMaximum;
  final String? zoneLabel;
  final String? statusMessage;

  factory _LiveHeartRateSnapshot.fromPolar({
    required PolarSdkController? polar,
    required int? maximumBpm,
  }) {
    if (polar == null ||
        (!polar.connected &&
            !polar.reconnecting &&
            polar.heartRateHistory.isEmpty)) {
      return _LiveHeartRateSnapshot(
        available: false,
        bpm: null,
        maximumBpm: maximumBpm,
        currentZone: null,
        fractionOfMaximum: null,
        zoneLabel: null,
        statusMessage: null,
      );
    }

    final age = polar.timeSinceHeartRate;
    final stale = age != null && age > const Duration(seconds: 5);
    final rawBpm = polar.bpm;
    final liveBpm =
        polar.connected && !stale && rawBpm != null && rawBpm > 0
            ? rawBpm
            : null;
    final zone = maximumBpm == null || liveBpm == null
        ? null
        : PolarHeartRateStats.zoneForBpm(liveBpm, maximumBpm);
    final fraction = maximumBpm == null || liveBpm == null
        ? null
        : liveBpm / maximumBpm;
    final zoneLabel = switch (zone) {
      final int z => 'Z$z',
      null when liveBpm == null => null,
      null when maximumBpm != null && liveBpm > maximumBpm => 'Above HRmax',
      _ => 'Below Z1',
    };
    final String? statusMessage;
    if (polar.reconnecting) {
      statusMessage = 'Reconnecting…';
    } else if (!polar.connected) {
      statusMessage = 'Disconnected';
    } else if (polar.strapContact == false) {
      statusMessage = 'Check strap contact';
    } else if (liveBpm == null) {
      statusMessage = 'Waiting for heart rate';
    } else {
      statusMessage = null;
    }

    return _LiveHeartRateSnapshot(
      available: true,
      bpm: liveBpm,
      maximumBpm: maximumBpm,
      currentZone: zone,
      fractionOfMaximum: fraction,
      zoneLabel: zoneLabel,
      statusMessage: statusMessage,
    );
  }
}

class _ExpandedCaptureCockpit extends StatelessWidget {
  const _ExpandedCaptureCockpit({
    super.key,
    required this.controller,
    required this.heartRate,
    required this.labelGroup,
  });

  final CaptureTimerController controller;
  final _LiveHeartRateSnapshot heartRate;
  final LabelGroup? labelGroup;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final surfaceColor =
        isDark ? colors.surfaceContainerHigh : colors.surface;
    final recessedColor =
        isDark ? colors.surfaceContainer : colors.surfaceContainerLowest;
    final maxHeight = (MediaQuery.sizeOf(context).height * 0.68).clamp(
      240.0,
      640.0,
    );
    final activeSegment = controller.activeSegment;
    final group = labelGroup;

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: colors.shadow.withValues(alpha: isDark ? 0.36 : 0.14),
            blurRadius: 24,
            offset: const Offset(0, -4),
          ),
        ],
      ),
      child: Material(
        color: surfaceColor,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: BorderSide(color: colors.outlineVariant),
        ),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Pinned visual handle + header bar.
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Center(
                  child: ExcludeSemantics(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: colors.outlineVariant,
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 6, 4),
                child: Row(
                  children: [
                    const RecordingActivityIndicator(
                      size: 14,
                      showIdleOutline: false,
                      padding: EdgeInsets.zero,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              context.tr('Session timer'),
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: colors.errorContainer.withValues(
                                alpha: isDark ? 0.75 : 0.85,
                              ),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              CaptureTimerController.formatDuration(
                                controller.elapsed,
                              ),
                              key: const Key('capture-total-elapsed'),
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: colors.onErrorContainer,
                                fontWeight: FontWeight.w800,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      key: const Key('floating-capture-dock-collapse'),
                      tooltip: context.tr('Minimize timer'),
                      constraints:
                          const BoxConstraints(minWidth: 48, minHeight: 48),
                      onPressed: () => controller.setExpanded(false),
                      icon: const Icon(Icons.keyboard_arrow_down_rounded),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: colors.outlineVariant),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Hero live telemetry panel: Polar HR Dial + Sub-timer.
                      _TelemetryHeroPanel(
                        controller: controller,
                        heartRate: heartRate,
                        backgroundColor: recessedColor,
                      ),
                      const SizedBox(height: 10),
                      // Sub-timer protocol actions.
                      if (activeSegment == null)
                        _ProtocolStartActions(
                          onStart: controller.startSegment,
                        )
                      else
                        _ActiveSegmentControls(
                          controller: controller,
                          activeSegment: activeSegment,
                        ),
                      if (controller.completedSegments.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        ExpansionTile(
                          key: const PageStorageKey(
                            'capture-completed-segments',
                          ),
                          tilePadding: EdgeInsets.zero,
                          dense: true,
                          title: Text(
                            context.trFormat(
                              'Completed sub-timers ({count})',
                              {'count': controller.completedSegments.length},
                            ),
                            style: theme.textTheme.labelLarge,
                          ),
                          children: [
                            for (final segment
                                in controller.completedSegments.reversed)
                              ListTile(
                                dense: true,
                                visualDensity: VisualDensity.compact,
                                contentPadding: EdgeInsets.zero,
                                leading: const Icon(
                                  Icons.flag_outlined,
                                  size: 18,
                                ),
                                title: Text(
                                  '${segment.number}. ${context.tr(segment.kind.label)} · '
                                  '${CaptureTimerController.formatDuration(segment.duration)}',
                                ),
                                subtitle: Text(
                                  context.trFormat(
                                    'Started at {time} total time',
                                    {
                                      'time':
                                          CaptureTimerController.formatDuration(
                                        segment.startedAt,
                                      ),
                                    },
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                      if (group != null) ...[
                        const SizedBox(height: 10),
                        Divider(height: 1, color: colors.outlineVariant),
                        const SizedBox(height: 8),
                        _FloatingLiveLabelsSection(labelGroup: group),
                      ],
                      const SizedBox(height: 6),
                      Text(
                        group == null
                            ? context.tr(
                                'Timing guide only; recorded data is unchanged.',
                              )
                            : context.tr(
                                'Timer is guide only; tapping labels logs timestamps.',
                              ),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TelemetryHeroPanel extends StatelessWidget {
  const _TelemetryHeroPanel({
    required this.controller,
    required this.heartRate,
    required this.backgroundColor,
  });

  final CaptureTimerController controller;
  final _LiveHeartRateSnapshot heartRate;
  final Color backgroundColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final zoneColors = PolarHeartRateDial.zoneColorsFor(theme.brightness);
    final activeSegment = controller.activeSegment;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: colors.outlineVariant.withValues(alpha: 0.8),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final showSideBySide =
              heartRate.available && constraints.maxWidth >= 300;
          final dialColumn = Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              PolarHeartRateDial(
                key: const Key('cockpit-heart-rate-dial'),
                bpm: heartRate.bpm,
                fractionOfMaximum: heartRate.fractionOfMaximum,
                currentZone: heartRate.currentZone,
                zoneColors: zoneColors,
                zoneLabel: heartRate.zoneLabel,
                hasMaximum: heartRate.maximumBpm != null,
                compact: true,
              ),
              if (heartRate.statusMessage != null) ...[
                const SizedBox(height: 4),
                Text(
                  context.tr(heartRate.statusMessage!),
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          );

          final timerColumn = _SubTimerSummaryPane(
            controller: controller,
            activeSegment: activeSegment,
            showPolarDisconnectedHint: !heartRate.available,
          );

          if (!heartRate.available) {
            return timerColumn;
          }

          if (showSideBySide) {
            return IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  SizedBox(width: 144, child: Center(child: dialColumn)),
                  VerticalDivider(
                    width: 20,
                    thickness: 1,
                    color: colors.outlineVariant,
                  ),
                  Expanded(child: timerColumn),
                ],
              ),
            );
          }

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(child: dialColumn),
              Divider(height: 20, color: colors.outlineVariant),
              timerColumn,
            ],
          );
        },
      ),
    );
  }
}

class _SubTimerSummaryPane extends StatelessWidget {
  const _SubTimerSummaryPane({
    required this.controller,
    required this.activeSegment,
    required this.showPolarDisconnectedHint,
  });

  final CaptureTimerController controller;
  final CaptureTimerActiveSegment? activeSegment;
  final bool showPolarDisconnectedHint;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final segment = activeSegment;

    if (segment == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: double.infinity,
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  context.tr('SUB-TIMER'),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colors.onSurfaceVariant,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.4,
                  ),
                ),
                if (showPolarDisconnectedHint)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: colors.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ExcludeSemantics(
                          child: Icon(
                            Icons.monitor_heart_outlined,
                            size: 13,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          context.tr('Polar H10 not connected'),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Text(
            context.tr('Not started'),
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            context.tr('Tap a protocol timer below when ready.'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        ],
      );
    }

    final segElapsed = controller.segmentElapsed;
    final maxMinutes = segment.kind.milestones.last;
    final progress =
        (segElapsed.inMilliseconds / Duration(minutes: maxMinutes).inMilliseconds)
            .clamp(0.0, 1.0);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: colors.primaryContainer,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                context.tr(segment.kind.label),
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colors.onPrimaryContainer,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            CaptureTimerController.formatDuration(segElapsed),
            key: const Key('capture-segment-elapsed'),
            style: theme.textTheme.headlineMedium?.copyWith(
              fontWeight: FontWeight.w800,
              color: colors.primary,
              height: 1.05,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: LinearProgressIndicator(
            value: progress,
            minHeight: 6,
            backgroundColor: colors.outlineVariant.withValues(alpha: 0.45),
            color: colors.primary,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          CaptureTimerController.milestoneGuidance(
            context,
            segment.kind,
            segElapsed,
          ),
          key: const Key('segment-milestone-guidance'),
          style: theme.textTheme.bodySmall?.copyWith(
            fontWeight: FontWeight.w700,
            color: colors.onSurface,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}

class _ProtocolStartActions extends StatelessWidget {
  const _ProtocolStartActions({required this.onStart});

  final ValueChanged<CaptureTimerSegmentKind> onStart;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth >= 280
            ? (constraints.maxWidth - 10) / 2
            : constraints.maxWidth;
        return Wrap(
          spacing: 10,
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
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                label: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.tr('Target HR'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      context.tr('4–6 min'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onPrimary
                            .withValues(alpha: 0.88),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            SizedBox(
              width: width,
              child: FilledButton.tonalIcon(
                key: const Key('start-recovery-segment'),
                onPressed: () => onStart(CaptureTimerSegmentKind.recovery),
                icon: const Icon(Icons.timelapse_outlined),
                style: FilledButton.styleFrom(
                  backgroundColor: theme.colorScheme.secondaryContainer,
                  foregroundColor: theme.colorScheme.onSecondaryContainer,
                  minimumSize: const Size(48, 56),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                label: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.tr('Recovery'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      context.tr('5 / 10 / 15 min'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSecondaryContainer
                            .withValues(alpha: 0.85),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _ActiveSegmentControls extends StatelessWidget {
  const _ActiveSegmentControls({
    required this.controller,
    required this.activeSegment,
  });

  final CaptureTimerController controller;
  final CaptureTimerActiveSegment activeSegment;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final segElapsed = controller.segmentElapsed;

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final minute in activeSegment.kind.milestones)
              _CockpitMilestoneChip(
                minutes: minute,
                reached: segElapsed >= Duration(minutes: minute),
              ),
          ],
        ),
        OutlinedButton.icon(
          key: const Key('end-segment'),
          onPressed: controller.finishSegment,
          icon: const Icon(Icons.stop_circle_outlined, size: 18),
          label: Text(context.tr('End sub-timer')),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(48, 48),
            side: BorderSide(color: colors.outline),
          ),
        ),
      ],
    );
  }
}

class _CockpitMilestoneChip extends StatelessWidget {
  const _CockpitMilestoneChip({
    required this.minutes,
    required this.reached,
  });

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
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: reached
              ? colors.primaryContainer.withValues(alpha: 0.8)
              : colors.surfaceContainerLow,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: reached ? colors.primary : colors.outlineVariant,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              reached ? Icons.check_circle : Icons.radio_button_unchecked,
              size: 16,
              color: reached ? colors.primary : colors.onSurfaceVariant,
            ),
            const SizedBox(width: 4),
            Text(
              context.trFormat('{minutes} min', {'minutes': minutes}),
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: reached
                        ? colors.onPrimaryContainer
                        : colors.onSurfaceVariant,
                    fontWeight: FontWeight.w700,
                  ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FloatingLiveLabelsSection extends StatelessWidget {
  const _FloatingLiveLabelsSection({required this.labelGroup});

  final LabelGroup labelGroup;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            ExcludeSemantics(
              child: Icon(
                Icons.label_outline,
                size: 18,
                color: colors.primary,
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                context.tr('Live segment labels'),
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: colors.secondaryContainer,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                context.tr('Logged to CSV'),
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colors.onSecondaryContainer,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ActiveLabelBar(
          labelGroup: labelGroup,
          selectionEnabled: true,
          showNoLabelOption: true,
        ),
      ],
    );
  }
}

class _CollapsedCapturePill extends StatelessWidget {
  const _CollapsedCapturePill({
    super.key,
    required this.controller,
    required this.heartRate,
    required this.activeLabel,
  });

  final CaptureTimerController controller;
  final _LiveHeartRateSnapshot heartRate;
  final Label? activeLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final surfaceColor =
        isDark ? colors.surfaceContainerHigh : colors.surface;
    final activeSegment = controller.activeSegment;
    final totalText = CaptureTimerController.formatDuration(controller.elapsed);
    final hrColor = PolarHeartRateDial.activeZoneColor(
          brightness: theme.brightness,
          zone: heartRate.currentZone,
        ) ??
        colors.primary;

    final String statusText;
    final Color statusColor;
    if (activeSegment != null) {
      statusText = '${context.tr(activeSegment.kind.label)} '
          '${CaptureTimerController.formatDuration(controller.segmentElapsed)}';
      statusColor = colors.primary;
    } else if (activeLabel != null) {
      statusText = activeLabel!.name;
      statusColor = colors.onSurface;
    } else {
      statusText = context.tr('Session timer');
      statusColor = colors.onSurfaceVariant;
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(28),
        boxShadow: [
          BoxShadow(
            color: colors.shadow.withValues(alpha: isDark ? 0.34 : 0.12),
            blurRadius: 16,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Material(
        color: surfaceColor,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(28),
          side: BorderSide(color: colors.outlineVariant),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => controller.setExpanded(true),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 2, 4),
              child: Row(
                children: [
                  const RecordingActivityIndicator(
                    size: 14,
                    showIdleOutline: false,
                    padding: EdgeInsets.zero,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final maxLeadWidth = heartRate.available
                            ? constraints.maxWidth * 0.64
                            : constraints.maxWidth * 0.45;
                        return Row(
                          children: [
                            ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth: maxLeadWidth,
                              ),
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      totalText,
                                      key: const Key(
                                        'floating-capture-total-elapsed',
                                      ),
                                      style:
                                          theme.textTheme.titleSmall?.copyWith(
                                        fontWeight: FontWeight.w800,
                                        fontFeatures: const [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                    if (heartRate.available) ...[
                                      const SizedBox(width: 8),
                                      Container(
                                        key: const Key(
                                          'floating-capture-pill-hr',
                                        ),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: hrColor.withValues(alpha: 0.13),
                                          borderRadius:
                                              BorderRadius.circular(999),
                                          border: Border.all(
                                            color:
                                                hrColor.withValues(alpha: 0.35),
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            ExcludeSemantics(
                                              child: Icon(
                                                Icons.favorite,
                                                size: 14,
                                                color: hrColor,
                                              ),
                                            ),
                                            const SizedBox(width: 4),
                                            Text(
                                              heartRate.bpm == null
                                                  ? '—'
                                                  : '${heartRate.bpm}',
                                              style: theme.textTheme.labelLarge
                                                  ?.copyWith(
                                                color: hrColor,
                                                fontWeight: FontWeight.w800,
                                                fontFeatures: const [
                                                  FontFeature.tabularFigures(),
                                                ],
                                              ),
                                            ),
                                            if (heartRate.currentZone != null &&
                                                heartRate.bpm != null) ...[
                                              const SizedBox(width: 4),
                                              Text(
                                                'Z${heartRate.currentZone}',
                                                style: theme
                                                    .textTheme.labelSmall
                                                    ?.copyWith(
                                                  color: hrColor,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Container(
                              width: 1,
                              height: 18,
                              color: colors.outlineVariant,
                            ),
                            const SizedBox(width: 8),
                            if (activeSegment == null &&
                                activeLabel != null) ...[
                              ExcludeSemantics(
                                child: Container(
                                  width: 9,
                                  height: 9,
                                  decoration: BoxDecoration(
                                    color: activeLabel!.color,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                            ],
                            Expanded(
                              child: Text(
                                statusText,
                                maxLines: 1,
                                softWrap: false,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: statusColor,
                                  fontWeight: FontWeight.w700,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                  IconButton(
                    key: const Key('floating-capture-dock-expand'),
                    tooltip: context.tr('Expand timer'),
                    constraints:
                        const BoxConstraints(minWidth: 48, minHeight: 48),
                    onPressed: () => controller.setExpanded(true),
                    icon: const Icon(Icons.keyboard_arrow_up_rounded),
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
