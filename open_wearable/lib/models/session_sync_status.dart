/// Arrival readiness and timing provenance, never a hardware-sync certificate.
class SessionSyncStatus {
  final Map<String, String> expected = {};
  final Map<String, int> firstReceived = {};
  final Map<String, int> lastReceived = {};
  final Map<String, String> warnings = {};
  int? readyAtUs;

  void expect(String key, String label) => expected[key] = label;

  /// Returns true only on the first transition to all requested inputs seen.
  bool received(String key, int elapsedUs) {
    firstReceived.putIfAbsent(key, () => elapsedUs);
    lastReceived[key] = elapsedUs;
    if (readyAtUs == null &&
        expected.isNotEmpty &&
        expected.keys.every(firstReceived.containsKey)) {
      readyAtUs = elapsedUs;
      return true;
    }
    return false;
  }

  List<String> get waiting => [
        for (final entry in expected.entries)
          if (!firstReceived.containsKey(entry.key)) entry.value,
      ];

  List<String> stale(int nowUs) => [
        for (final entry in expected.entries)
          if (lastReceived[entry.key] case final last?)
            if (nowUs - last > 3000000) entry.value,
      ];

  Map<String, Object?> toJson() => {
        'reference_clock': 'capture_session_monotonic',
        'hardware_shared_clock': false,
        'cross_device_accuracy_us': null,
        'validation_status': 'requires_physical_reference_validation',
        'readiness_definition':
            'At least one observation from each requested input; not a simultaneous sampling trigger or proof of continuous coverage',
        'expected_inputs': expected,
        'first_received_elapsed_us': firstReceived,
        'last_received_elapsed_us': lastReceived,
        'all_inputs_first_seen_elapsed_us': readyAtUs,
        'never_received': waiting,
        'active_timing_warnings': warnings,
        'elastech_sample_time':
            'Unknown: BLE notification receipt time only; no device timestamp or hardware sequence. Frames combined in one notification share its receipt time.',
        'polar_sample_time':
            'Original device_timestamp_ns; map separately per connection_segment. setLocalTime success does not measure clock error',
        'audio_sample_time':
            'Use audio_timestamp_anchor per record_id and segment when mapping_status permits; route latency remains uncalibrated',
      };
}
