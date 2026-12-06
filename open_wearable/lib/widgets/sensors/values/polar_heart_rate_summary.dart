import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../l10n/app_l10n.dart';
import '../../../models/polar_heart_rate_stats.dart';

/// Current heart rate, signal status and optional time-in-zone details.
class PolarHeartRateSummary extends StatelessWidget {
  const PolarHeartRateSummary({
    super.key,
    required this.bpm,
    required this.status,
    required this.stats,
    required this.elapsed,
    required this.recording,
    required this.maximumBpm,
    required this.onEditParticipant,
    this.lastReading,
  });

  final int? bpm;
  final String status;
  final PolarHeartRateStats stats;
  final Duration? elapsed;
  final bool recording;
  final int? maximumBpm;
  final VoidCallback? onEditParticipant;
  final String? lastReading;

  static String _clock(Duration elapsed) {
    String twoDigits(int value) => value.toString().padLeft(2, '0');
    return '${twoDigits(elapsed.inHours)}:'
        '${twoDigits(elapsed.inMinutes.remainder(60))}:'
        '${twoDigits(elapsed.inSeconds.remainder(60))}';
  }

  @override
  Widget build(BuildContext context) {
    final maximum = maximumBpm;
    final currentBpm = bpm;
    final currentZone = maximum == null || currentBpm == null
        ? null
        : PolarHeartRateStats.zoneForBpm(currentBpm, maximum);
    final zoneColors = Theme.of(context).brightness == Brightness.dark
        ? _HeartRateZones._dark
        : _HeartRateZones._light;
    final fractionOfMaximum =
        maximum == null || currentBpm == null ? null : currentBpm / maximum;
    final zoneLabel = PolarHeartRateDial.zoneLabelFor(
      bpm: currentBpm,
      zone: currentZone,
      maximumBpm: maximum,
    );
    final gauge = PolarHeartRateDial(
      bpm: currentBpm,
      fractionOfMaximum: fractionOfMaximum,
      currentZone: currentZone,
      zoneColors: zoneColors,
      zoneLabel: zoneLabel,
      hasMaximum: maximum != null,
      onEditParticipant: onEditParticipant,
    );
    final metrics = Column(
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: _HeartRateMetric(
                label: context.tr(recording ? 'Session avg' : 'Avg · 60 s'),
                value: stats.averageBpm == null
                    ? '—'
                    : '${stats.averageBpm!.round()} bpm',
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _HeartRateMetric(
                label: context.tr(recording ? 'Session peak' : 'Peak · 60 s'),
                value: stats.peakBpm == null ? '—' : '${stats.peakBpm} bpm',
              ),
            ),
          ],
        ),
        const Divider(height: 20),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: _HeartRateMetric(
                label: recording ? 'Recording time' : 'Preview time',
                value: elapsed == null ? '—' : _clock(elapsed!),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _HeartRateMetric(
                label: 'Signal',
                value: status,
                detail: lastReading,
              ),
            ),
          ],
        ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        gauge,
        const Divider(height: 20),
        metrics,
        const SizedBox(height: 6),
        ExpansionTile(
          key: const PageStorageKey('polar-h10-time-in-zones'),
          tilePadding: EdgeInsets.zero,
          title: Text(
            context.tr(
              recording ? 'Time in zones · Session' : 'Time in zones · 60 s',
            ),
          ),
          children: [
            _HeartRateZones(
              stats: stats,
              maximumBpm: maximumBpm,
              currentZone: currentZone,
              zoneColors: zoneColors,
            ),
          ],
        ),
      ],
    );
  }
}

String _zoneRange(int number) {
  final start = 40 + number * 10;
  return '$start–${start + 10}%';
}

/// A restrained two-part heartbeat whose period follows the measured BPM.
class PolarHeartbeatIcon extends StatefulWidget {
  const PolarHeartbeatIcon({
    super.key,
    required this.bpm,
    required this.color,
    this.size = 26,
  });

  final int? bpm;
  final Color color;
  final double size;

  static Duration periodForBpm(int bpm) {
    if (bpm <= 0) {
      throw ArgumentError.value(bpm, 'bpm', 'Must be greater than zero');
    }
    return Duration(
      microseconds: (Duration.microsecondsPerMinute / bpm).round(),
    );
  }

  @override
  State<PolarHeartbeatIcon> createState() => _PolarHeartbeatIconState();
}

class _PolarHeartbeatIconState extends State<PolarHeartbeatIcon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: PolarHeartbeatIcon.periodForBpm(
        widget.bpm == null || widget.bpm! <= 0 ? 60 : widget.bpm!,
      ),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant PolarHeartbeatIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.bpm != widget.bpm) _syncAnimation();
  }

  void _syncAnimation() {
    final bpm = widget.bpm;
    final reduceMotion =
        MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (bpm == null || bpm <= 0 || reduceMotion) {
      _controller.stop();
      _controller.value = 0;
      return;
    }

    // Keep the current phase when a new BPM arrives so frequent Polar packets
    // do not continually restart and suppress the visible heartbeat.
    _controller.duration = PolarHeartbeatIcon.periodForBpm(bpm);
    if (!_controller.isAnimating) _controller.repeat();
  }

  static double _pulse(double phase) {
    if (phase < 0.18) {
      return math.sin(math.pi * phase / 0.18);
    }
    if (phase >= 0.20 && phase < 0.40) {
      return 0.55 * math.sin(math.pi * (phase - 0.20) / 0.20);
    }
    return 0;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final pulse = _pulse(_controller.value);
          return SizedBox.square(
            dimension: widget.size + 10,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Container(
                  width: widget.size + 8,
                  height: widget.size + 8,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: widget.color.withValues(
                      alpha: 0.06 + pulse * 0.12,
                    ),
                  ),
                ),
                Transform.scale(
                  scale: 1 + pulse * 0.22,
                  child: Icon(
                    Icons.favorite,
                    size: widget.size,
                    color: widget.color,
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// Reusable 5-zone semi-circular Polar heart-rate dial.
///
/// Used both in the full Polar H10 Live Data summary card and in compact mode
/// inside the floating capture cockpit so clinicians can monitor live BPM and
/// %HRmax alongside protocol sub-timers and segment labels.
class PolarHeartRateDial extends StatelessWidget {
  const PolarHeartRateDial({
    super.key,
    required this.bpm,
    required this.fractionOfMaximum,
    required this.currentZone,
    required this.zoneColors,
    required this.zoneLabel,
    required this.hasMaximum,
    this.onEditParticipant,
    this.compact = false,
    this.markerFraction = 0.85,
  });

  final int? bpm;
  final double? fractionOfMaximum;
  final int? currentZone;
  final List<Color> zoneColors;
  final String? zoneLabel;
  final bool hasMaximum;
  final VoidCallback? onEditParticipant;
  final bool compact;

  /// Fraction of HRmax to mark with a static notch on the arc (the study's
  /// 85% target line). Null hides the marker.
  final double? markerFraction;

  static List<Color> zoneColorsFor(Brightness brightness) =>
      brightness == Brightness.dark
          ? _HeartRateZones._dark
          : _HeartRateZones._light;

  static Color? activeZoneColor({
    required Brightness brightness,
    required int? zone,
  }) {
    if (zone == null || zone < 1 || zone > 5) return null;
    return zoneColorsFor(brightness)[zone - 1];
  }

  /// Single source for the dial's zone caption so the Live Data summary and
  /// the recording cockpit always show the same text.
  static String? zoneLabelFor({int? bpm, int? zone, int? maximumBpm}) {
    return switch (zone) {
      final int value => 'Z$value',
      null when bpm == null => null,
      null when maximumBpm != null && bpm > maximumBpm => 'Above HRmax',
      _ => 'Below Z1',
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final value = bpm;
    final fraction = fractionOfMaximum;
    final activeColor = activeZoneColor(
      brightness: theme.brightness,
      zone: currentZone,
    );
    final dialWidth = compact ? 132.0 : 200.0;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          label: value == null
              ? context.tr('Current heart rate unavailable')
              : context.trFormat(
                  'Current heart rate, {value} beats per minute',
                  {'value': value},
                ),
          excludeSemantics: true,
          child: SizedBox(
            width: dialWidth,
            child: AspectRatio(
              aspectRatio: 1.55,
              child: Stack(
                alignment: Alignment.bottomCenter,
                children: [
                  Positioned.fill(
                    child: CustomPaint(
                      painter: _HeartRateDialPainter(
                        zoneColors: zoneColors,
                        currentZone: currentZone,
                        position: fraction == null
                            ? null
                            : (2 * fraction - 1).clamp(0.0, 1.0),
                        neutral: colors.onSurfaceVariant,
                        // The notch only means something once an HRmax is
                        // known; the compact dial is too small for a label.
                        markerPosition: !hasMaximum ||
                                markerFraction == null
                            ? null
                            : (2 * markerFraction! - 1).clamp(0.0, 1.0),
                        markerLabel: !hasMaximum ||
                                markerFraction == null ||
                                compact
                            ? null
                            : '${(markerFraction! * 100).round()}%',
                      ),
                    ),
                  ),
                  FractionallySizedBox(
                    widthFactor: 0.58,
                    heightFactor: 0.74,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.bottomCenter,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          PolarHeartbeatIcon(
                            key: compact
                                ? const Key('cockpit-heartbeat-icon')
                                : const Key('polar-heartbeat-icon'),
                            bpm: value,
                            color: activeColor ?? colors.primary,
                            size: compact ? 20 : 26,
                          ),
                          Text(
                            value?.toString() ?? '—',
                            style: (compact
                                    ? theme.textTheme.headlineMedium
                                    : theme.textTheme.headlineLarge)
                                ?.copyWith(
                              fontWeight: FontWeight.bold,
                              height: 1.05,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                          Text('bpm', style: theme.textTheme.labelMedium),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (hasMaximum)
          Padding(
            padding: EdgeInsets.only(top: compact ? 4 : 8),
            child: Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: compact ? 6 : 10,
              runSpacing: 4,
              children: [
                Text(
                  fraction == null
                      ? context.trFormat(
                          '{fraction}% of HRmax',
                          {'fraction': '—'},
                        )
                      : context.trFormat(
                          '{fraction}% of HRmax',
                          {'fraction': (fraction * 100).toStringAsFixed(1)},
                        ),
                  style: (compact
                          ? theme.textTheme.labelLarge
                          : theme.textTheme.titleMedium)
                      ?.copyWith(
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                if (zoneLabel case final label? when fraction != null)
                  compact
                      ? Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: (activeColor ?? colors.primary)
                                .withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: (activeColor ?? colors.primary)
                                  .withValues(alpha: 0.45),
                            ),
                          ),
                          child: Text(
                            context.tr(label),
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: activeColor ?? colors.primary,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        )
                      : Text(
                          context.tr(label),
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
              ],
            ),
          ),
        if (!compact && onEditParticipant != null)
          TextButton(
            onPressed: onEditParticipant,
            child: Text(
              context.tr(hasMaximum ? 'Edit participant' : 'Set participant'),
            ),
          ),
      ],
    );
  }
}

class _HeartRateDialPainter extends CustomPainter {
  const _HeartRateDialPainter({
    required this.zoneColors,
    required this.currentZone,
    required this.position,
    required this.neutral,
    this.markerPosition,
    this.markerLabel,
  });

  final List<Color> zoneColors;
  final int? currentZone;
  final double? position;
  final Color neutral;

  /// Static protocol notch (e.g. 85% HRmax) in dial position space 0..1.
  final double? markerPosition;
  final String? markerLabel;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height - 8);
    final radius = size.width / 2 - 13;
    if (radius <= 0) return;
    final arc = Rect.fromCircle(center: center, radius: radius);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.round;
    const sweep = math.pi / 5;
    const gap = 0.11;
    for (final (index, color) in zoneColors.indexed) {
      final selected = index + 1 == currentZone;
      paint.color = position == null
          ? neutral.withValues(alpha: 0.24)
          : color.withValues(alpha: selected ? 1 : 0.43);
      canvas.drawArc(
        arc,
        math.pi + index * sweep + gap / 2,
        sweep - gap,
        false,
        paint,
      );
    }
    if (markerPosition case final marker?) {
      final angle = math.pi * (1 + marker);
      final radial = Offset(math.cos(angle), math.sin(angle));
      final tickPaint = Paint()
        ..color = neutral
        ..strokeWidth = 2.5
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(
        center + radial * (radius - 7),
        center + radial * (radius + 7),
        tickPaint,
      );
      if (markerLabel case final label?) {
        final painter = TextPainter(
          text: TextSpan(
            text: label,
            style: TextStyle(
              color: neutral,
              fontSize: 10,
              fontWeight: FontWeight.w700,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        final anchor = center + radial * (radius + 15);
        painter.paint(
          canvas,
          anchor - Offset(painter.width / 2, painter.height / 2),
        );
      }
    }
    final value = position;
    if (value == null) return;
    final angle = math.pi * (1 + value);
    final radial = Offset(math.cos(angle), math.sin(angle));
    final tangent = Offset(-radial.dy, radial.dx);
    final tip = center + radial * (radius + 6);
    final base = center + radial * (radius + 12);
    final marker = Path()
      ..moveTo(tip.dx, tip.dy)
      ..lineTo(base.dx + tangent.dx * 4, base.dy + tangent.dy * 4)
      ..lineTo(base.dx - tangent.dx * 4, base.dy - tangent.dy * 4)
      ..close();
    canvas.drawPath(marker, Paint()..color = neutral);
  }

  @override
  bool shouldRepaint(covariant _HeartRateDialPainter oldDelegate) =>
      oldDelegate.position != position ||
      oldDelegate.currentZone != currentZone ||
      oldDelegate.neutral != neutral ||
      oldDelegate.markerPosition != markerPosition ||
      oldDelegate.markerLabel != markerLabel ||
      !listEquals(oldDelegate.zoneColors, zoneColors);
}

class _HeartRateMetric extends StatelessWidget {
  const _HeartRateMetric({
    required this.label,
    required this.value,
    this.detail,
  });

  final String label;
  final String value;
  final String? detail;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(context.tr(label), style: theme.textTheme.labelMedium),
        const SizedBox(height: 4),
        Text(context.tr(value), style: theme.textTheme.titleMedium),
        if (detail != null)
          Text(context.tr(detail!), style: theme.textTheme.bodySmall),
      ],
    );
  }
}

class _HeartRateZones extends StatelessWidget {
  const _HeartRateZones({
    required this.stats,
    required this.maximumBpm,
    required this.currentZone,
    required this.zoneColors,
  });

  // Polar's zone colors, adjusted for visibility on each theme surface.
  static const _light = [
    Color(0xff657279),
    Color(0xff057eab),
    Color(0xff598009),
    Color(0xff9c6800),
    Color(0xffc41f4e),
  ];
  static const _dark = [
    Color(0xffa9b6be),
    Color(0xff50c7e8),
    Color(0xffa9d54b),
    Color(0xffffca43),
    Color(0xffff6586),
  ];

  final PolarHeartRateStats stats;
  final int? maximumBpm;
  final int? currentZone;
  final List<Color> zoneColors;

  String _duration(Duration time) {
    return '${time.inMinutes}:${time.inSeconds.remainder(60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final maximum = maximumBpm;
    final (:zones, :outside) = maximum == null
        ? (zones: List.filled(5, Duration.zero), outside: Duration.zero)
        : stats.timeInZones(maximum);
    final total = zones.fold(outside, (sum, duration) => sum + duration);
    final labels = theme.textTheme.labelSmall;
    final rangeStyle = labels?.copyWith(
      color: colors.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (maximum != null)
          Align(
            alignment: Alignment.centerRight,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                context.trFormat(
                  'Estimated HRmax · {maximum} bpm',
                  {'maximum': maximum},
                ),
                style: labels,
              ),
            ),
          ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final (index, duration) in zones.indexed)
              Expanded(
                child: _ZoneColumn(
                  number: index + 1,
                  duration: maximum == null ? null : _duration(duration),
                  fraction: total == Duration.zero
                      ? 0
                      : duration.inMicroseconds / total.inMicroseconds,
                  color: zoneColors[index],
                  selected: currentZone == index + 1,
                  rangeStyle: rangeStyle,
                ),
              ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Wrap(
            alignment: outside > Duration.zero
                ? WrapAlignment.spaceBetween
                : WrapAlignment.end,
            spacing: 12,
            runSpacing: 2,
            children: [
              if (outside > Duration.zero)
                Text(
                  context.trFormat(
                    'Outside zones · {duration}',
                    {'duration': _duration(outside)},
                  ),
                  style: labels,
                ),
              Text('% of HRmax', style: rangeStyle),
            ],
          ),
        ),
      ],
    );
  }
}

class _ZoneColumn extends StatelessWidget {
  const _ZoneColumn({
    required this.number,
    required this.duration,
    required this.fraction,
    required this.color,
    required this.selected,
    required this.rangeStyle,
  });

  final int number;
  final String? duration;
  final double fraction;
  final Color color;
  final bool selected;
  final TextStyle? rangeStyle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final rangeLabel = _zoneRange(number);
    final description = '$rangeLabel of HRmax, ${duration ?? 'HRmax required'}';
    return Semantics(
      label: 'Zone $number, $description',
      selected: selected,
      excludeSemantics: true,
      child: Tooltip(
        excludeFromSemantics: true,
        message: 'Zone $number · $description',
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: Column(
            children: [
              SizedBox(
                height: 56,
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: Container(
                    width: 24,
                    height: math.max(3, 56 * fraction),
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: fraction == 0 ? 0.55 : 1),
                      borderRadius: BorderRadius.circular(3),
                      border: selected
                          ? Border.all(color: theme.colorScheme.onSurface)
                          : null,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Z$number',
                style: theme.textTheme.labelSmall?.copyWith(
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(rangeLabel, style: rangeStyle),
              ),
              const SizedBox(height: 2),
              FittedBox(
                fit: BoxFit.scaleDown,
                child:
                    Text(duration ?? '—', style: theme.textTheme.labelMedium),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
