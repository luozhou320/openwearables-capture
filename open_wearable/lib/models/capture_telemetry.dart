import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'capture_session_clock.dart';
import 'polar_heart_rate_stats.dart';
import 'session_sync_status.dart';

/// An unfiltered belt observation on the session receipt clock.
class BeltObservation {
  const BeltObservation(this.elapsedUs, this.raw, this.rateFieldRaw);
  final int elapsedUs;
  final double raw;
  final int? rateFieldRaw;
}

/// Received-sample statistics. These are not device loss counters or sync bounds.
class CaptureStreamStats {
  CaptureStreamStats(this.device, this.sensor);
  final String device;
  final String sensor;
  int count = 0;
  int lastReceivedUs = 0;
  int? firstReceivedUs;
  double? latest;
  final List<double> preview = [];
  final ListQueue<BeltObservation> beltHistory = ListQueue();
  int maxReceiptGapUs = 0;
  int longGapCount = 0;
  int? rateFieldRaw;

  double get observedRate => count > 1 && lastReceivedUs > firstReceivedUs!
      ? (count - 1) * 1000000 / (lastReceivedUs - firstReceivedUs!)
      : 0;

  Map<String, Object?> toJson() => {
        'device': device,
        'sensor': sensor,
        'received_samples': count,
        'clock_domain': CaptureSessionClock.domain,
        'first_received_elapsed_us': firstReceivedUs,
        'last_received_elapsed_us': lastReceivedUs,
        'observed_receive_rate_hz': observedRate,
        'max_receipt_gap_us': maxReceiptGapUs,
        'receipt_gaps_over_2s': longGapCount,
        if (sensor == 'ELASTECH') 'latest_rate_field_raw': rateFieldRaw,
      };
}

/// Bounded dashboard previews, repainted at most four times per second.
class CaptureTelemetry extends ChangeNotifier {
  final Map<String, CaptureStreamStats> streams = {};
  PolarHeartRateStats _polarHeartRate = PolarHeartRateStats();
  PolarHeartRateStats get polarHeartRate => _polarHeartRate;
  CaptureSessionClock _clock = CaptureSessionClock();
  Timer? _notification;
  bool _disposed = false;
  bool demo = false;
  bool active = false;
  String? error;
  SessionSyncStatus synchronization = SessionSyncStatus();
  int get nowUs => _clock.elapsedMicroseconds;
  CaptureSessionClock get clock => _clock;

  CaptureStreamStats? get belt {
    for (final stream in streams.values) {
      if (stream.sensor == 'ELASTECH') return stream;
    }
    return null;
  }

  void reset({required bool isDemo, CaptureSessionClock? clock}) {
    streams.clear();
    _polarHeartRate = PolarHeartRateStats();
    _clock = clock ?? CaptureSessionClock();
    demo = isDemo;
    active = true;
    error = null;
    synchronization = SessionSyncStatus();
    _schedule();
  }

  void observe(
    String device,
    String sensor,
    Iterable<num> values, {
    required int elapsedUs,
    int samples = 1,
    int? rateFieldRaw,
  }) {
    if (_disposed) return;
    final state = streams.putIfAbsent(
      '$device\u0000$sensor',
      () => CaptureStreamStats(device, sensor),
    );
    // Use the exact stamp written to CSV, never a second clock read here.
    if (state.count > 0) {
      final gap = elapsedUs - state.lastReceivedUs;
      state.maxReceiptGapUs = math.max(state.maxReceiptGapUs, gap);
      if (gap > 2000000) state.longGapCount++;
    }
    state.firstReceivedUs ??= elapsedUs;
    state.lastReceivedUs = elapsedUs;
    state.count += samples;
    final finite =
        values.where((v) => v.isFinite).map((v) => v.toDouble()).toList();
    if (finite.isNotEmpty) {
      state.latest = finite.last;
      if (sensor == 'ELASTECH') {
        state.rateFieldRaw = rateFieldRaw;
        state.beltHistory
            .add(BeltObservation(elapsedUs, finite.last, rateFieldRaw));
        // Three minutes at the measured ~20 Hz, with an independent count cap.
        // This bounds UI memory only; every accepted frame is still saved.
        while (state.beltHistory.length > 5000 ||
            state.beltHistory.first.elapsedUs < elapsedUs - 180000000) {
          state.beltHistory.removeFirst();
        }
      }
      // PCM display is an envelope, not an audio waveform at the screen rate.
      final value = sensor == 'MICROPHONE'
          ? finite.map((v) => v.abs()).reduce(math.max)
          : finite.last;
      if (state.preview.length < 128) {
        state.preview.add(value);
      } else {
        state.preview.removeAt(0);
        state.preview.add(value);
      }
    }
    _schedule();
  }

  void reportError(String message) {
    error = message;
    _schedule();
  }

  void finish({bool stopClock = true}) {
    active = false;
    if (stopClock) _clock.stop();
    _schedule();
  }

  List<Map<String, Object?>> get summary =>
      streams.values.map((s) => s.toJson()).toList();
  void _schedule() {
    if (_disposed || _notification != null) return;
    _notification = Timer(const Duration(milliseconds: 250), () {
      _notification = null;
      if (!_disposed) notifyListeners();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _notification?.cancel();
    super.dispose();
  }
}
