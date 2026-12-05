import 'dart:async';
import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../l10n/app_l10n.dart';
import '../../../models/polar_heart_rate_stats.dart';
import '../../../models/polar_sdk_controller.dart';
import '../../../view_models/sensor_recorder_provider_facade.dart';
import '../../settings/research_participant_dialog.dart';
import 'live_data_graph_settings.dart';
import 'live_status_badge.dart';
import 'polar_heart_rate_summary.dart';
import 'polar_raw_waveform_charts.dart';

class PolarH10LiveChart extends StatefulWidget {
  const PolarH10LiveChart({
    super.key,
    required this.polar,
    required this.settings,
    required this.recorder,
    required this.recording,
    this.compact = false,
  });

  final PolarSdkController polar;
  final LiveDataGraphSettings settings;
  final SensorRecorderProvider recorder;
  final bool recording;
  final bool compact;

  @override
  State<PolarH10LiveChart> createState() => _PolarH10LiveChartState();
}

class _PolarH10LiveChartState extends State<PolarH10LiveChart> {
  static const _staleAfter = PolarHeartRateStats.maxGap;
  Timer? _refresh;
  bool _waveformPreviewRequested = false;

  @override
  void initState() {
    super.initState();
    _syncWaveformPreviewRequest();
    _refresh = Timer.periodic(const Duration(seconds: 1), (_) {
      if (widget.recording || widget.polar.heartRateHistory.isNotEmpty) {
        setState(() {});
      }
    });
  }

  @override
  void didUpdateWidget(covariant PolarH10LiveChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.polar, widget.polar)) {
      if (_waveformPreviewRequested) {
        unawaited(oldWidget.polar.setWaveformPreview(false));
      }
      _waveformPreviewRequested = false;
    }
    _syncWaveformPreviewRequest();
  }

  void _syncWaveformPreviewRequest() {
    final requested = !widget.compact && widget.settings.liveUpdatesEnabled;
    if (requested == _waveformPreviewRequested) return;
    _waveformPreviewRequested = requested;
    unawaited(widget.polar.setWaveformPreview(requested));
  }

  @override
  void dispose() {
    if (_waveformPreviewRequested) {
      unawaited(widget.polar.setWaveformPreview(false));
    }
    _refresh?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: widget.polar,
        builder: (context, _) => ListenableBuilder(
          listenable: widget.recorder,
          builder: (context, _) {
            final polar = widget.polar;
            final age = polar.timeSinceHeartRate;
            final stale = age != null && age > _staleAfter;
            final liveSignal =
                polar.connected && !stale && polar.strapContact != false;
            final currentBpm = liveSignal ? polar.bpm : null;
            final currentRrMs = liveSignal ? polar.rrMs.lastOrNull : null;
            final status = polar.reconnecting
                ? 'Reconnecting…'
                : !polar.connected
                    ? 'Disconnected'
                    : stale
                        ? 'No recent heart-rate data'
                        : polar.strapContact == false
                            ? 'Check strap contact'
                            : currentBpm == null || currentBpm <= 0
                                ? 'Waiting for heart rate'
                                : 'Receiving';
            final theme = Theme.of(context);
            final showGraphs = widget.settings.liveUpdatesEnabled;
            final now = polar.receiptTime;
            // Keep the latest visible window on screen during interruptions.
            final end = stale ? now - age + _staleAfter : now;
            final readings = polar.heartRateHistory
                .where(
                  (reading) =>
                      end - reading.receivedAt <=
                      PolarSdkController.heartRateWindow,
                )
                .toList();
            final recorder = widget.recorder;
            final recording = widget.recording;
            final participant = recorder.researchParticipant;
            final stats = recording
                ? recorder.captureTelemetry.polarHeartRate
                : PolarHeartRateStats();
            if (!recording) {
              for (final reading in readings) {
                stats.observe(
                  reading.bpm,
                  reading.receivedAt,
                  reading.connectionSegment,
                );
              }
            }
            final hasHeartRate =
                showGraphs && readings.any((reading) => reading.bpm != null);
            final hasIntervals =
                readings.any((reading) => reading.rrMs.isNotEmpty);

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
                              context.tr('Polar H10 · Heart rate'),
                              style: theme.textTheme.titleMedium,
                            ),
                          ),
                          if (!widget.compact) ...[
                            const SizedBox(width: 12),
                            ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth: constraints.maxWidth * 0.55,
                              ),
                              child: LiveStatusBadge(
                                key: const Key('polar-live-status'),
                                deviceName: 'Polar H10',
                                status: status,
                                receiving: status == 'Receiving',
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (widget.compact)
                      _CompactPolarSummary(
                        bpm: currentBpm,
                        rrMs: currentRrMs,
                        status: status,
                        lastReading: age != null && (stale || !polar.connected)
                            ? context.trFormat(
                                'Last reading {seconds} s ago',
                                {'seconds': age.inSeconds},
                              )
                            : null,
                      )
                    else
                      PolarHeartRateSummary(
                        bpm: (currentBpm ?? 0) > 0 ? currentBpm : null,
                        status: status,
                        stats: stats,
                        elapsed: recording
                            ? recorder.sessionElapsed
                            : polar.previewElapsed,
                        recording: recording,
                        maximumBpm: participant?.estimatedHrmaxBpm,
                        onEditParticipant: recorder.isRecordingLocked
                            ? null
                            : () => showResearchParticipantDialog(
                                  context,
                                  recorder,
                                ),
                        lastReading: age != null && (stale || !polar.connected)
                            ? context.trFormat(
                                'Last reading {seconds} s ago',
                                {'seconds': age.inSeconds},
                              )
                            : null,
                      ),
                    if (!widget.compact) ...[
                      const SizedBox(height: 12),
                      if (!showGraphs)
                        TextButton(
                          onPressed: () => context.push('/settings/general'),
                          child: Text(
                            context.tr('Live graphs disabled. Open settings'),
                          ),
                        ),
                      if (hasHeartRate) ...[
                        const SizedBox(height: 8),
                        _PolarTrend(readings: readings, end: end, rr: false),
                      ] else if (showGraphs &&
                          !widget.settings.hideGraphsWithoutData)
                        SizedBox(
                          height: 160,
                          child: Center(
                            child:
                                Text(context.tr('Awaiting heart-rate samples')),
                          ),
                        ),
                      if (showGraphs)
                        ExpansionTile(
                          key: const PageStorageKey('polar-h10-rr-intervals'),
                          tilePadding: EdgeInsets.zero,
                          title: Text(context.tr('RR interval trend')),
                          children: [
                            if (hasIntervals)
                              _PolarTrend(
                                  readings: readings, end: end, rr: true)
                            else
                              Padding(
                                padding: const EdgeInsets.only(bottom: 12),
                                child: Text(
                                    context.tr('Waiting for RR intervals')),
                              ),
                          ],
                        ),
                      if (showGraphs)
                        PolarRawWaveformCharts(
                          preview: polar.waveformPreview,
                          enabled: showGraphs,
                          hideWithoutData:
                              widget.settings.hideGraphsWithoutData,
                          recording: recording,
                          waveformsRequested: polar.recordWaveforms,
                          streamStates: polar.streamStates,
                          streamWarnings: polar.streamWarnings,
                          streamError: polar.error,
                        ),
                    ],
                  ],
                ),
              ),
            );
          },
        ),
      );
}

class _CompactPolarSummary extends StatelessWidget {
  const _CompactPolarSummary({
    required this.bpm,
    required this.rrMs,
    required this.status,
    this.lastReading,
  });

  final int? bpm;
  final int? rrMs;
  final String status;
  final String? lastReading;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final hasError = status == 'No recent heart-rate data' ||
        status == 'Check strap contact';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.trFormat(
            'Heart rate: {bpm}',
            {'bpm': bpm == null ? '—' : '$bpm bpm'},
          ),
          style: Theme.of(context).textTheme.titleLarge,
        ),
        Text(
          context.trFormat(
            'RR interval: {rr}',
            {'rr': rrMs == null ? '—' : '$rrMs ms'},
          ),
        ),
        const SizedBox(height: 4),
        Text(
          context.tr(status),
          style: TextStyle(
            color: hasError ? colors.error : colors.onSurface,
          ),
        ),
        if (lastReading case final reading?)
          Text(
            reading,
            style: TextStyle(color: colors.error),
          ),
      ],
    );
  }
}

class _PolarTrend extends StatelessWidget {
  const _PolarTrend({
    required this.readings,
    required this.end,
    required this.rr,
  });

  final List<PolarHeartRateReading> readings;
  final Duration end;
  final bool rr;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final axisText = theme.textTheme.labelSmall;
    final spots = <FlSpot>[];
    PolarHeartRateReading? previous;
    var invalidReading = false;
    var min = double.infinity;
    var max = double.negativeInfinity;
    for (final reading in readings) {
      final bpm = reading.bpm;
      final values = rr ? reading.rrMs : [if (bpm != null) bpm];
      if (values.isEmpty) {
        invalidReading = true;
        continue;
      }
      if (!rr &&
          previous != null &&
          (invalidReading ||
              reading.connectionSegment != previous.connectionSegment ||
              reading.receivedAt - previous.receivedAt >
                  const Duration(seconds: 3))) {
        spots.add(FlSpot.nullSpot);
      }
      final x = (reading.receivedAt - end).inMicroseconds / 1000000;
      for (final value in values) {
        final y = value.toDouble();
        if (rr && spots.isNotEmpty) spots.add(FlSpot.nullSpot);
        spots.add(FlSpot(x, y));
        min = math.min(min, y);
        max = math.max(max, y);
      }
      previous = reading;
      invalidReading = false;
    }
    final tickStep = rr ? 50 : 5;
    final interval =
        (math.max(1, ((max - min) / (tickStep * 3)).ceil()) * tickStep)
            .toDouble();
    final unit = rr ? 'ms' : 'bpm';
    return Semantics(
      label: rr
          ? context.tr(
              'RR intervals in milliseconds over the last 60 seconds, by packet receipt time',
            )
          : context.tr(
              'Heart rate in beats per minute over the last 60 seconds',
            ),
      child: SizedBox(
        height: 160,
        child: RepaintBoundary(
          child: LineChart(
            key: Key(rr ? 'polar-rr-chart' : 'polar-heart-rate-chart'),
            LineChartData(
              minX: -PolarSdkController.heartRateWindow.inSeconds.toDouble(),
              maxX: 0,
              minY: ((min - interval / 2) / interval).floor() * interval,
              maxY: ((max + interval / 2) / interval).ceil() * interval,
              clipData: const FlClipData.all(),
              lineTouchData: const LineTouchData(enabled: false),
              borderData: FlBorderData(show: false),
              gridData: FlGridData(
                horizontalInterval: interval,
                verticalInterval: 15,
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
                  axisNameSize: 30,
                  sideTitles: SideTitles(
                    showTitles: true,
                    reservedSize: 46,
                    interval: interval,
                    getTitlesWidget: (value, meta) => SideTitleWidget(
                      meta: meta,
                      space: 4,
                      child: Text(value.toStringAsFixed(0), style: axisText),
                    ),
                  ),
                ),
                bottomTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    reservedSize: 27,
                    interval: 30,
                    getTitlesWidget: (value, meta) => SideTitleWidget(
                      meta: meta,
                      fitInside: SideTitleFitInsideData.fromTitleMeta(meta),
                      child: Text('${value.toInt()} s', style: axisText),
                    ),
                  ),
                ),
              ),
              lineBarsData: [
                LineChartBarData(
                  spots: spots,
                  color: colors.primary,
                  // Several RR intervals can arrive in the same packet.
                  barWidth: 2,
                  dotData: FlDotData(
                    show: true,
                    getDotPainter: (_, __, ___, ____) => FlDotCirclePainter(
                      color: colors.primary,
                      radius: 2,
                      strokeWidth: 0,
                    ),
                  ),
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
