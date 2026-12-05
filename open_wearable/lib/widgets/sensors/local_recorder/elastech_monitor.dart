import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import '../../../models/capture_session_clock.dart';
import '../../../models/capture_telemetry.dart';
import '../values/live_status_badge.dart';

/// Raw belt monitoring. Pausing affects charts only, never the recorder.
class ElasTechMonitor extends StatefulWidget {
  const ElasTechMonitor({
    super.key,
    required this.telemetry,
    this.livePreview = false,
    this.compact = false,
    this.numericOnly = false,
  });
  final CaptureTelemetry telemetry;
  final bool livePreview;
  final bool compact;
  final bool numericOnly;

  @override
  State<ElasTechMonitor> createState() => _ElasTechMonitorState();
}

class _ElasTechMonitorState extends State<ElasTechMonitor> {
  int _windowSeconds = 50;
  List<BeltObservation>? _frozen;
  int? _frozenAtUs;
  CaptureSessionClock? _session;
  Timer? _refresh;

  @override
  void initState() {
    super.initState();
    // Also advance the empty tail and stale state when frames stop arriving.
    _refresh = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && (widget.telemetry.active || widget.livePreview)) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _refresh?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: widget.telemetry,
        builder: (context, _) {
          final telemetry = widget.telemetry;
          if (!identical(_session, telemetry.clock)) {
            _session = telemetry.clock;
            _frozen = null;
            _frozenAtUs = null;
          }
          final stream = telemetry.belt;
          final now = telemetry.nowUs;
          final hasData = stream != null && stream.count > 0;
          final age =
              hasData ? math.max(0, now - stream.lastReceivedUs) / 1e6 : null;
          final stale = age != null &&
              (telemetry.active || widget.livePreview) &&
              (age > 2 || !telemetry.active);
          final status = !hasData
              ? (telemetry.active
                  ? 'Waiting for belt data'
                  : widget.livePreview
                      ? 'Not connected'
                      : 'Start recording to view live data')
              : !telemetry.active
                  ? (widget.livePreview ? 'Disconnected' : 'Last session')
                  : stale
                      ? 'No recent data'
                      : 'Receiving';
          final colors = Theme.of(context).colorScheme;
          final history = _frozen ??
              stream?.beltHistory.toList() ??
              const <BeltObservation>[];
          final end = _frozenAtUs ??
              (widget.livePreview && stale && stream != null
                  ? math.min(now, stream.lastReceivedUs + 2000000)
                  : now);
          final rr = stream?.rateFieldRaw;
          final rrAvailable = rr != null && rr > 0;
          final seconds = hasData || telemetry.active ? now ~/ 1000000 : 0;
          final duration =
              '${(seconds ~/ 60).toString().padLeft(2, '0')}:${(seconds % 60).toString().padLeft(2, '0')}';
          return Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  LayoutBuilder(
                    builder: (context, constraints) => Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: Text(
                            'ElasTech respiration',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                        if (widget.livePreview && !widget.numericOnly) ...[
                          const SizedBox(width: 12),
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: constraints.maxWidth * 0.55,
                            ),
                            child: LiveStatusBadge(
                              key: const Key('elastech-live-status'),
                              deviceName: 'ElasTech',
                              status: status,
                              receiving: status == 'Receiving',
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (!widget.livePreview || widget.numericOnly)
                    Text(
                      widget.livePreview
                          ? status
                          : '${telemetry.demo ? 'SYNTHETIC · ' : ''}$status · Session $duration',
                      style: TextStyle(
                        color: stale ? colors.error : colors.onSurface,
                      ),
                    ),
                  if (stale)
                    Text(
                      'Last frame ${age.toStringAsFixed(1)} s ago. Check the ElasTech belt and Bluetooth.',
                      style: TextStyle(color: colors.error),
                    ),
                  if (widget.numericOnly) ...[
                    const SizedBox(height: 16),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final columns = constraints.maxWidth >= 280 ? 2 : 1;
                        final width =
                            (constraints.maxWidth - (columns - 1) * 12) /
                                columns;
                        return Wrap(
                          spacing: 12,
                          runSpacing: 12,
                          children: [
                            _Metric(
                              width: width,
                              label: 'Latest raw value',
                              value: stream?.latest?.toStringAsFixed(0) ?? '—',
                              note: 'Raw units · uncalibrated',
                            ),
                            _Metric(
                              width: width,
                              label: 'Respiratory rate',
                              value: stale
                                  ? '—'
                                  : rrAvailable
                                      ? '$rr'
                                      : '—',
                              note: stale
                                  ? 'Awaiting new data'
                                  : rrAvailable
                                      ? 'breaths/min · device estimate'
                                      : 'Awaiting an estimate',
                            ),
                          ],
                        );
                      },
                    ),
                  ] else if (widget.compact) ...[
                    const SizedBox(height: 8),
                    Text(
                      !stale && rrAvailable
                          ? 'Respiratory rate: $rr breaths/min'
                          : 'Respiratory rate: —',
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Raw waveform · last $_windowSeconds s',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    const SizedBox(height: 8),
                    _BeltChart(
                      history: history,
                      endUs: end,
                      windowSeconds: _windowSeconds,
                      rate: false,
                      height: 160,
                    ),
                  ] else ...[
                    const SizedBox(height: 16),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final columns = constraints.maxWidth >= 660
                            ? 3
                            : constraints.maxWidth >= 280
                                ? 2
                                : 1;
                        final width =
                            (constraints.maxWidth - (columns - 1) * 12) /
                                columns;
                        return Wrap(
                          spacing: 12,
                          runSpacing: 12,
                          children: [
                            _Metric(
                              width: width,
                              label: 'Latest raw value',
                              value: stream?.latest?.toStringAsFixed(0) ?? '—',
                              note: 'Raw units · uncalibrated',
                            ),
                            _Metric(
                              width: width,
                              label: 'Respiratory rate',
                              value: stale
                                  ? '—'
                                  : rrAvailable
                                      ? '$rr'
                                      : '—',
                              note: stale
                                  ? 'Awaiting new data'
                                  : rrAvailable
                                      ? 'breaths/min · device estimate'
                                      : 'Awaiting an estimate',
                            ),
                            _Metric(
                              width: width,
                              label: 'Mean receive rate',
                              value: hasData && stream.count > 1
                                  ? stream.observedRate.toStringAsFixed(2)
                                  : '—',
                              note: widget.livePreview
                                  ? 'Hz · received while connected'
                                  : 'Hz · received this session',
                            ),
                          ],
                        );
                      },
                    ),
                    const SizedBox(height: 20),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        for (final seconds in [10, 30, 50])
                          ChoiceChip(
                            materialTapTargetSize: MaterialTapTargetSize.padded,
                            label: Text('$seconds s'),
                            selected: _windowSeconds == seconds,
                            onSelected: (_) =>
                                setState(() => _windowSeconds = seconds),
                          ),
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                          icon: Icon(
                            _frozen == null ? Icons.pause : Icons.play_arrow,
                          ),
                          label: Text(
                            _frozen == null ? 'Pause charts' : 'Resume charts',
                          ),
                          onPressed: !hasData
                              ? null
                              : () => setState(() {
                                    if (_frozen == null) {
                                      _frozen = List.of(stream.beltHistory);
                                      _frozenAtUs = telemetry.nowUs;
                                    } else {
                                      _frozen = null;
                                      _frozenAtUs = null;
                                    }
                                  }),
                        ),
                      ],
                    ),
                    if (_frozen != null)
                      const Padding(
                        padding: EdgeInsets.only(top: 8),
                        child: Text('Charts paused. Recording is unaffected.'),
                      ),
                    const SizedBox(height: 16),
                    Text(
                      'Raw waveform · last $_windowSeconds s',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    const SizedBox(height: 8),
                    _BeltChart(
                      history: history,
                      endUs: end,
                      windowSeconds: _windowSeconds,
                      rate: false,
                    ),
                    const SizedBox(height: 20),
                    Text(
                      'Respiratory rate trend · last 3 min',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    const SizedBox(height: 8),
                    _BeltChart(
                      history: history,
                      endUs: end,
                      windowSeconds: 180,
                      rate: true,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      '${stream?.count ?? 0} frames · Longest receive interval ${hasData && stream.count > 1 ? '${(stream.maxReceiptGapUs / 1000).toStringAsFixed(1)} ms' : '—'}',
                    ),
                    Text(
                      'Intervals over 2 s: ${stream?.longGapCount ?? 0}${stale ? ' (plus the current interruption)' : ''}',
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'A frequency value of 0 means no valid estimate. Timing reflects receipt by the app.',
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      );
}

class _Metric extends StatelessWidget {
  const _Metric({
    required this.width,
    required this.label,
    required this.value,
    required this.note,
  });
  final double width;
  final String label, value, note;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: Theme.of(context).textTheme.labelLarge),
            const SizedBox(height: 4),
            Text(
              value,
              style: Theme.of(context)
                  .textTheme
                  .headlineMedium
                  ?.copyWith(fontWeight: FontWeight.w600),
            ),
            Text(note, style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
      );
}

class _BeltChart extends StatelessWidget {
  const _BeltChart({
    required this.history,
    required this.endUs,
    required this.windowSeconds,
    required this.rate,
    this.height,
  });
  final List<BeltObservation> history;
  final int endUs, windowSeconds;
  final bool rate;
  final double? height;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final visible = history
        .where(
          (p) =>
              p.elapsedUs >= endUs - windowSeconds * 1000000 &&
              p.elapsedUs <= endUs,
        )
        .toList();
    final empty =
        rate ? !visible.any((p) => (p.rateFieldRaw ?? 0) > 0) : visible.isEmpty;
    return Semantics(
      label: rate
          ? 'Device-estimated respiratory rate in breaths per minute. Unknown estimates are blank.'
          : 'Raw waveform. Time is seconds before the chart end; values are uncalibrated raw units.',
      child: RepaintBoundary(
        child: SizedBox(
          height: height ?? (rate ? 150 : 230),
          width: double.infinity,
          child: Stack(
            children: [
              Positioned.fill(
                child: CustomPaint(
                  painter: _BeltPainter(
                    visible,
                    endUs,
                    windowSeconds,
                    rate,
                    rate ? colors.onTertiaryContainer : colors.primary,
                    colors.outlineVariant,
                    colors.onSurface,
                    math.min(MediaQuery.textScalerOf(context).scale(11), 16),
                    Theme.of(context).textTheme.bodySmall?.fontFamily ??
                        'Roboto',
                  ),
                ),
              ),
              if (empty)
                Center(
                  child: Padding(
                    padding: const EdgeInsets.only(left: 56),
                    child: Text(
                      rate ? 'Awaiting a device estimate' : 'Awaiting raw data',
                      textAlign: TextAlign.center,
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

/// Draws actual receipt times. Unknown estimates and >2 s gaps break the line.
class _BeltPainter extends CustomPainter {
  _BeltPainter(
    this.points,
    this.endUs,
    this.seconds,
    this.rate,
    this.color,
    this.gridColor,
    this.textColor,
    this.fontSize,
    this.fontFamily,
  );
  final List<BeltObservation> points;
  final int endUs, seconds;
  final bool rate;
  final Color color, gridColor, textColor;
  final double fontSize;
  final String fontFamily;

  double? value(BeltObservation p) => rate
      ? (p.rateFieldRaw != null && p.rateFieldRaw! > 0
          ? p.rateFieldRaw!.toDouble()
          : null)
      : p.raw;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromLTRB(
      fontSize * 4.5 + 8,
      12,
      size.width - 8,
      size.height - fontSize * 2.5,
    );
    if (rect.width <= 0 || rect.height <= 0) return;
    final values = points.map(value).whereType<double>().toList();
    var low = values.isEmpty ? 0.0 : values.reduce(math.min);
    var high = values.isEmpty ? 1.0 : values.reduce(math.max);
    if (rate) {
      low = 0;
      high = math.max(20, (high / 5).ceil() * 5.0);
    } else {
      final padding = math.max(5.0, (high - low) * .12);
      low = (low - padding).floorToDouble();
      high = (high + padding).ceilToDouble();
    }
    void label(String text, double x, double y, {bool right = false}) {
      final painter = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            color: textColor,
            fontSize: fontSize,
            fontFamily: fontFamily,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      painter.paint(canvas, Offset(right ? x - painter.width : x, y));
    }

    final grid = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    for (var i = 0; i < 3; i++) {
      final y = rect.top + i * rect.height / 2;
      canvas.drawLine(Offset(rect.left, y), Offset(rect.right, y), grid);
      label(
        (high - (high - low) * i / 2).toStringAsFixed(0),
        rect.left - 8,
        y - fontSize * .6,
        right: true,
      );
      final x = rect.left + i * rect.width / 2;
      canvas.drawLine(Offset(x, rect.top), Offset(x, rect.bottom), grid);
      final text = '${-(seconds * (2 - i) / 2).round()}s';
      label(text, i == 2 ? rect.right : x, rect.bottom + 8, right: i == 2);
    }
    canvas.save();
    canvas.clipRect(rect);
    final path = Path();
    BeltObservation? previous;
    double? previousY;
    Offset? last;
    for (final point in points) {
      final v = value(point);
      if (v == null) {
        previous = null;
        previousY = null;
        continue;
      }
      final x = rect.right -
          (endUs - point.elapsedUs) / (seconds * 1000000) * rect.width;
      final y = rect.bottom - (v - low) / (high - low) * rect.height;
      if (previous == null || point.elapsedUs - previous.elapsedUs > 2000000) {
        path.moveTo(x, y);
      } else {
        if (rate) path.lineTo(x, previousY!);
        path.lineTo(x, y);
      }
      previous = point;
      previousY = y;
      last = Offset(x, y);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..strokeWidth = 1.8
        ..style = PaintingStyle.stroke,
    );
    if (last != null) canvas.drawCircle(last, 2.5, Paint()..color = color);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _BeltPainter oldDelegate) => true;
}
