/// Diagnostics for mapping a device clock to the phone's Unix clock.
/// A successful write acknowledges a software offset update. Sampling clocks
/// and cross-device accuracy still need independent measurement.
abstract class TimeSyncDiagnostics {
  TimeSyncMeasurement? get lastTimeSyncMeasurement;
  bool get timeSyncWritesAllowed;

  /// Measures the existing clock mapping without updating the device clock.
  Future<TimeSyncMeasurement> measureTimeOffset();

  /// Disabling writes cancels active synchronization and waits for submitted
  /// writes to settle. A failure means capture must wait or reconnect.
  Future<void> setTimeSyncWritesAllowed(bool allowed);

  Future<void> cancelTimeSynchronization();
}

class TimeSyncSample {
  const TimeSyncSample({
    required this.sequence,
    required this.phoneSendUnixUs,
    required this.deviceReceiveUs,
    required this.deviceSendUs,
    required this.phoneReceiveUnixUs,
    required this.phoneSendMonotonicUs,
    required this.phoneReceiveMonotonicUs,
  });

  final int sequence;
  final int phoneSendUnixUs;
  final int deviceReceiveUs;
  final int deviceSendUs;
  final int phoneReceiveUnixUs;
  final int phoneSendMonotonicUs;
  final int phoneReceiveMonotonicUs;

  int get roundTripUs => phoneReceiveMonotonicUs - phoneSendMonotonicUs;
  int get deviceProcessingUs => deviceSendUs - deviceReceiveUs;
  int get transportRoundTripUs => roundTripUs - deviceProcessingUs;

  /// Add this to the current device timestamp to estimate phone Unix time.
  double get phoneMinusDeviceOffsetUs =>
      ((phoneSendUnixUs - deviceReceiveUs) +
          (phoneReceiveUnixUs - deviceSendUs)) /
      2;

  int get phoneWallClockChangeUs =>
      (phoneReceiveUnixUs - phoneSendUnixUs) - roundTripUs;

  Map<String, Object> toJson() => {
        'sequence': sequence,
        't1_phone_unix_us': phoneSendUnixUs,
        't2_device_us': deviceReceiveUs,
        't3_device_us': deviceSendUs,
        't4_phone_unix_us': phoneReceiveUnixUs,
        't1_phone_monotonic_us': phoneSendMonotonicUs,
        't4_phone_monotonic_us': phoneReceiveMonotonicUs,
        'round_trip_us': roundTripUs,
        'device_processing_us': deviceProcessingUs,
        'transport_round_trip_us': transportRoundTripUs,
        'phone_minus_device_offset_us': phoneMinusDeviceOffsetUs,
        'phone_wall_clock_change_us': phoneWallClockChangeUs,
      };
}

class TimeSyncMeasurement {
  TimeSyncMeasurement({
    required this.deviceId,
    required this.startedUnixUs,
    required this.completedUnixUs,
    required this.probeOnly,
    required this.success,
    required this.offsetApplied,
    required List<TimeSyncSample> samples,
    this.selectedSample,
    this.appliedOffsetUs,
    this.error,
    this.clockWriteOutcomeUnknown = false,
    this.clockWriteSkippedReason,
  }) : samples = List.unmodifiable(samples);

  final String deviceId;
  final int startedUnixUs;
  final int completedUnixUs;
  final bool probeOnly;
  final bool success;
  final bool offsetApplied;
  final List<TimeSyncSample> samples;
  final TimeSyncSample? selectedSample;
  final int? appliedOffsetUs;
  final String? error;
  final bool clockWriteOutcomeUnknown;
  final String? clockWriteSkippedReason;

  Map<String, Object?> toJson() {
    final offsets = samples
        .map((sample) => sample.phoneMinusDeviceOffsetUs)
        .toList()
      ..sort();
    final middle = offsets.length ~/ 2;
    final median = offsets.isEmpty
        ? null
        : offsets.length.isOdd
            ? offsets[middle]
            : (offsets[middle - 1] + offsets[middle]) / 2;
    return {
      'device_id': deviceId,
      'mode': probeOnly ? 'measure_only' : 'offset_write',
      'success': success,
      'offset_applied': offsetApplied,
      'clock_write_outcome_unknown': clockWriteOutcomeUnknown,
      if (clockWriteSkippedReason != null)
        'clock_write_skipped_reason': clockWriteSkippedReason,
      'started_unix_us': startedUnixUs,
      'completed_unix_us': completedUnixUs,
      'host_clock_domain': 'phone_unix_microseconds',
      'host_rtt_clock_domain': 'dart_stopwatch_since_measurement_start',
      'device_clock_domain': 'openearable_current_time_us',
      'offset_direction': 'phone_time_minus_device_time',
      'estimator': 'four_timestamp_minimum_transport_rtt',
      'selected_sequence': selectedSample?.sequence,
      'estimated_offset_us': selectedSample?.phoneMinusDeviceOffsetUs,
      'median_offset_us': median,
      'offset_spread_us': offsets.isEmpty ? null : offsets.last - offsets.first,
      'applied_offset_us': appliedOffsetUs,
      'conditional_half_rtt_us': selectedSample == null
          ? null
          : selectedSample!.transportRoundTripUs / 2,
      'uncertainty_assumptions':
          'Half RTT describes possible path asymmetry under nonnegative delays, '
              'stable clocks and accurate T1-T4 readings. It does not include '
              'sensor timestamp error or prove cross-device sampling accuracy.',
      'cross_device_accuracy_us': null,
      'samples': samples.map((sample) => sample.toJson()).toList(),
      if (error != null) 'error': error,
    };
  }
}
