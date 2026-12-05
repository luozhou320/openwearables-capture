import 'dart:async';
import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';

import '../../../l10n/app_l10n.dart';
import '../../../models/polar_waveform_preview.dart';

/// Inline, throttled charts for raw H10 batches. Pausing never stops capture.
class PolarRawWaveformCharts extends StatefulWidget {
  const PolarRawWaveformCharts({
    super.key,
    required this.preview,
    required this.enabled,
    required this.hideWithoutData,
    required this.recording,
    required this.waveformsRequested,
    this.streamStates = const {},
    this.streamWarnings = const {},
    this.streamError,
  });

  final PolarWaveformPreview preview;
  final bool enabled;
  final bool hideWithoutData;
  final bool recording;
  final bool waveformsRequested;
  final Map<String, Map<String, dynamic>> streamStates;
  final Map<String, String> streamWarnings;
  final String? streamError;

  @override
  State<PolarRawWaveformCharts> createState() => _PolarRawWaveformChartsState();
}

class _PolarRawWaveformChartsState extends State<PolarRawWaveformCharts> {
  Timer? _refresh;
  List<PolarEcgSample> _ecg = const [];
  List<PolarAccSample> _acc = const [];
  int _revision = -1;
  bool _paused = false;

  @override
  void initState() {
    super.initState();
    _syncSnapshot();
    _refresh = Timer.periodic(
      const Duration(milliseconds: 250),
      (_) => _syncSnapshot(),
    );
  }

  @override
  void didUpdateWidget(covariant PolarRawWaveformCharts oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.preview, widget.preview) ||
        oldWidget.enabled != widget.enabled) {
      _revision = -1;
      _syncSnapshot();
    }
  }

  @override
  void dispose() {
    _refresh?.cancel();
    super.dispose();
  }

  void _syncSnapshot() {
    if (!mounted || _paused || !widget.enabled) return;
    if (_revision == widget.preview.revision) return;
    setState(() {
      _revision = widget.preview.revision;
      _ecg = widget.preview.ecgSamples.toList(growable: false);
      _acc = widget.preview.accSamples.toList(growable: false);
    });
  }

  void _togglePaused() {
    if (!_paused) {
      setState(() => _paused = true);
      return;
    }
    _paused = false;
    _revision = -1;
    _syncSnapshot();
  }

  @override
  Widget build(BuildContext context) {
    final hasEcg = _ecg.isNotEmpty;
    final hasAcc = _acc.isNotEmpty;
    if (widget.hideWithoutData &&
        !hasEcg &&
        !hasAcc &&
        !widget.waveformsRequested) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final latestEcg = _ecg.lastOrNull;
    final latestAcc = _acc.lastOrNull;
    final startupStatus = _startupStatus(
      context,
      hasEcg: hasEcg,
      hasAcc: hasAcc,
    );
    final isFailure = startupStatus != null &&
        widget.streamWarnings.isEmpty &&
        widget.streamError != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(height: 24),
        Text(context.tr('Raw waveforms'), style: theme.textTheme.titleSmall),
        const SizedBox(height: 4),
        Text(
          context.tr(
            "Last 5 s · seconds before each stream's latest sample · Polar device timestamps",
          ),
          style: theme.textTheme.bodySmall,
        ),
        if (startupStatus case final status?)
          Padding(
            padding: const EdgeInsets.only(top: 16, bottom: 8),
            child: Text(
              context.tr(status),
              key: const Key('polar-raw-startup-status'),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: isFailure ? theme.colorScheme.error : null,
              ),
            ),
          ),
        if (hasEcg) ...[
          const SizedBox(height: 16),
          Text('ECG', style: theme.textTheme.titleSmall),
          Text('Latest ${latestEcg!.uv.toStringAsFixed(0)} µV'),
          const SizedBox(height: 8),
          _RawLineChart<PolarEcgSample>(
            chartKey: const Key('polar-ecg-chart'),
            samples: _ecg,
            value: (sample) => sample.uv,
            unit: 'µV',
            semanticsLabel:
                'Polar ECG in microvolts over the last five seconds, using device timestamps',
            height: 170,
          ),
        ],
        if (hasAcc) ...[
          const SizedBox(height: 20),
          Text(context.tr('Acceleration'), style: theme.textTheme.titleSmall),
          Text(
            'Latest X ${latestAcc!.xMg.toStringAsFixed(0)} · '
            'Y ${latestAcc.yMg.toStringAsFixed(0)} · '
            'Z ${latestAcc.zMg.toStringAsFixed(0)} mg',
          ),
          for (final (axis, unit, selector, key) in [
            (
              'X',
              'mg',
              (PolarAccSample sample) => sample.xMg,
              const Key('polar-acc-x-chart'),
            ),
            (
              'Y',
              'mg',
              (PolarAccSample sample) => sample.yMg,
              const Key('polar-acc-y-chart'),
            ),
            (
              'Z',
              'mg',
              (PolarAccSample sample) => sample.zMg,
              const Key('polar-acc-z-chart'),
            ),
          ]) ...[
            const SizedBox(height: 12),
            Text(
              context.trFormat('{axis} axis', {'axis': axis}),
              style: theme.textTheme.labelLarge,
            ),
            const SizedBox(height: 4),
            _RawLineChart<PolarAccSample>(
              chartKey: key,
              samples: _acc,
              value: selector,
              unit: unit,
              semanticsLabel:
                  'Polar acceleration $axis axis in milligravity over the last five seconds, using device timestamps',
              height: 132,
            ),
          ],
        ],
        if (hasEcg || hasAcc) ...[
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(48, 48),
              ),
              onPressed: _togglePaused,
              icon: Icon(_paused ? Icons.play_arrow : Icons.pause),
              label: Text(
                context.tr(_paused ? 'Resume raw charts' : 'Pause raw charts'),
              ),
            ),
          ),
          if (_paused)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                context.tr('Raw charts paused. Recording is unaffected.'),
              ),
            ),
          ExpansionTile(
            key: const PageStorageKey('polar-raw-recent-samples'),
            tilePadding: EdgeInsets.zero,
            title: Text(context.tr('Recent raw samples')),
            children: [
              if (hasEcg)
                _RecentSamplesTable(
                  title: 'ECG · µV',
                  headers: [context.tr('Time (s)'), 'ECG'],
                  rows: [
                    for (final sample in _ecg.takeLast(5))
                      [
                        _relativeSeconds(
                          sample.timestampNs,
                          _ecg.last.timestampNs,
                        ),
                        sample.uv.toStringAsFixed(0),
                      ],
                  ],
                ),
              if (hasAcc)
                _RecentSamplesTable(
                  title: 'Acceleration · mg',
                  headers: [context.tr('Time (s)'), 'X', 'Y', 'Z'],
                  rows: [
                    for (final sample in _acc.takeLast(5))
                      [
                        _relativeSeconds(
                          sample.timestampNs,
                          _acc.last.timestampNs,
                        ),
                        sample.xMg.toStringAsFixed(0),
                        sample.yMg.toStringAsFixed(0),
                        sample.zMg.toStringAsFixed(0),
                      ],
                  ],
                ),
            ],
          ),
        ],
      ],
    );
  }

  String? _startupStatus(
    BuildContext context, {
    required bool hasEcg,
    required bool hasAcc,
  }) {
    if (!widget.waveformsRequested) {
      return hasEcg || hasAcc
          ? null
          : context.tr(
              'Enable “Record raw ECG and acceleration” in Devices to request these streams.',
            );
    }
    final warnings = [
      for (final stream in ['ECG', 'ACC'])
        if (widget.streamWarnings[stream] case final warning?) warning,
    ].toSet();
    if (warnings.isNotEmpty) return warnings.join('\n');
    if (widget.streamError case final error?) return error;
    if (hasEcg && hasAcc) return null;

    final missing = [
      if (!hasEcg) 'ECG',
      if (!hasAcc) 'acceleration',
    ];
    final displayMissing = missing.map(context.tr).join(context.tr(' and '));
    final starting = missing.any(
      (stream) =>
          widget.streamStates[stream == 'ECG' ? 'ECG' : 'ACC']?['state'] ==
          'starting',
    );
    if (starting) {
      return context.trFormat(
        'Starting H10 {streams}. Waiting for the stream to become ready.',
        {'streams': displayMissing},
      );
    }
    return widget.recording
        ? context.trFormat(
            'Recording is active. Waiting for {streams} samples.',
            {'streams': displayMissing},
          )
        : context.trFormat(
            'Live Data is requesting raw streams. Waiting for {streams} samples.',
            {'streams': displayMissing},
          );
  }

  static String _relativeSeconds(int timestampNs, int endNs) =>
      ((timestampNs - endNs) / 1e9).toStringAsFixed(3);
}

extension<T extends PolarWaveformSample> on Iterable<T> {
  List<T> takeLast(int count) {
    final list = toList(growable: false);
    return list.sublist(math.max(0, list.length - count));
  }
}

class _RawLineChart<T extends PolarWaveformSample> extends StatelessWidget {
  const _RawLineChart({
    required this.chartKey,
    required this.samples,
    required this.value,
    required this.unit,
    required this.semanticsLabel,
    required this.height,
  });

  final Key chartKey;
  final List<T> samples;
  final double Function(T sample) value;
  final String unit;
  final String semanticsLabel;
  final double height;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final axisText = Theme.of(context).textTheme.labelSmall;
    final endNs = samples.last.timestampNs;
    final cutoffNs = endNs - PolarWaveformPreview.window.inMicroseconds * 1000;
    final spots = <FlSpot>[];
    T? previous;
    var low = double.infinity;
    var high = double.negativeInfinity;
    for (final sample in samples) {
      if (sample.timestampNs < cutoffNs) continue;
      if (previous != null &&
          (sample.connectionSegment != previous.connectionSegment ||
              sample.timestampNs <= previous.timestampNs ||
              sample.timestampNs - previous.timestampNs > 100000000)) {
        spots.add(FlSpot.nullSpot);
      }
      final y = value(sample);
      spots.add(FlSpot((sample.timestampNs - endNs) / 1e9, y));
      low = math.min(low, y);
      high = math.max(high, y);
      previous = sample;
    }
    final range = _AxisRange(low, high, targetSteps: height < 150 ? 3 : 4);
    return Semantics(
      label: semanticsLabel,
      child: SizedBox(
        height: height,
        child: RepaintBoundary(
          child: LineChart(
            key: chartKey,
            LineChartData(
              minX: -PolarWaveformPreview.window.inSeconds.toDouble(),
              maxX: 0,
              minY: range.minimum,
              maxY: range.maximum,
              clipData: const FlClipData.all(),
              lineTouchData: const LineTouchData(enabled: false),
              borderData: FlBorderData(show: false),
              gridData: FlGridData(
                horizontalInterval: range.interval,
                verticalInterval: 1,
                getDrawingHorizontalLine: (_) => FlLine(
                  color: colors.outlineVariant,
                  strokeWidth: 1,
                ),
                getDrawingVerticalLine: (_) => FlLine(
                  color: colors.outlineVariant,
                  strokeWidth: 1,
                ),
              ),
              titlesData: FlTitlesData(
                topTitles: const AxisTitles(),
                rightTitles: const AxisTitles(),
                leftTitles: AxisTitles(
                  axisNameWidget: Text(unit, style: axisText),
                  axisNameSize: 24,
                  sideTitles: SideTitles(
                    showTitles: true,
                    reservedSize: 58,
                    interval: range.interval,
                    getTitlesWidget: (tick, meta) => SideTitleWidget(
                      meta: meta,
                      fitInside: SideTitleFitInsideData.fromTitleMeta(meta),
                      space: 4,
                      child: Text(
                        tick.toStringAsFixed(range.decimals),
                        style: axisText,
                      ),
                    ),
                  ),
                ),
                bottomTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    reservedSize: 28,
                    interval: 1,
                    getTitlesWidget: (tick, meta) => SideTitleWidget(
                      meta: meta,
                      fitInside: SideTitleFitInsideData.fromTitleMeta(meta),
                      child: Text(
                        tick == 0 ? '0 s' : '${tick.toInt()} s',
                        style: axisText,
                      ),
                    ),
                  ),
                ),
              ),
              lineBarsData: [
                LineChartBarData(
                  spots: spots,
                  color: colors.primary,
                  barWidth: 1.6,
                  isCurved: false,
                  dotData: const FlDotData(show: false),
                ),
              ],
            ),
            duration: Duration.zero,
          ),
        ),
      ),
    );
  }
}

class _AxisRange {
  factory _AxisRange(double low, double high, {int targetSteps = 4}) {
    if (!low.isFinite || !high.isFinite) {
      return _AxisRange._(0, 1, 0.5, 1);
    }
    final spread = high - low;
    final padding = spread == 0 ? math.max(1, low.abs() * 0.1) : spread * 0.05;
    low -= padding;
    high += padding;
    final rawStep = (high - low) / targetSteps;
    final exponent = (math.log(rawStep) / math.ln10).floor();
    final magnitude = math.pow(10, exponent).toDouble();
    final fraction = rawStep / magnitude;
    final niceFraction = fraction <= 1
        ? 1.0
        : fraction <= 2
            ? 2.0
            : fraction <= 2.5
                ? 2.5
                : fraction <= 5
                    ? 5.0
                    : 10.0;
    final interval = niceFraction * magnitude;
    final minimum = (low / interval).floor() * interval;
    var maximum = (high / interval).ceil() * interval;
    if (maximum <= minimum) maximum = minimum + interval;
    final decimals = interval >= 1
        ? 0
        : ((interval * 10) - (interval * 10).roundToDouble()).abs() < 0.000001
            ? 1
            : 2;
    return _AxisRange._(minimum, maximum, interval, decimals);
  }

  const _AxisRange._(
    this.minimum,
    this.maximum,
    this.interval,
    this.decimals,
  );

  final double minimum;
  final double maximum;
  final double interval;
  final int decimals;
}

class _RecentSamplesTable extends StatelessWidget {
  const _RecentSamplesTable({
    required this.title,
    required this.headers,
    required this.rows,
  });

  final String title;
  final List<String> headers;
  final List<List<String>> rows;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.labelSmall?.copyWith(
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    Widget cell(String text, {bool header = false}) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 5),
          child: Text(
            text,
            style: style?.copyWith(
              fontWeight: header ? FontWeight.w700 : FontWeight.w400,
            ),
          ),
        );
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: theme.textTheme.labelLarge),
          const SizedBox(height: 4),
          Table(
            children: [
              TableRow(
                children: [
                  for (final header in headers) cell(header, header: true),
                ],
              ),
              for (final row in rows)
                TableRow(children: [for (final value in row) cell(value)]),
            ],
          ),
        ],
      ),
    );
  }
}
