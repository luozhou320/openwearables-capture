# OpenWearables audio timing fork

Based on `record_android` 2.3.0, https://github.com/llfbandit/record/tree/main/record_android.
The upstream LICENSE is retained. The application's `dependency_overrides` selects this copy.

This fork preserves the recording path, container and capture/routing behavior. It adds Android
AudioRecord timing metadata and checks that file writes consume the whole PCM buffer. It does not
synchronize earbud oscillators or calibrate LE Audio transport, DSP, codec or physical mic latency.

## Native contract, schema version 1

Subscribe to EventChannel `openwearables/audio_timing` **before** starting capture. There is no event
replay. Preview/stream capture has `recording_path: null`; filter by the exact session WAV path.
All events have `record_id` (new UUID per PCM reader/recording), `event_sequence`, `recording_path`,
`segment`, `observed_host_monotonic_ns`, `timebase: android_elapsed_realtime_nanos`,
`sample_rate_hz`, `channel_count`, `encoding: pcm_s16le`, `container`, `audio_source`,
`file_frames_written` and `actual_route` (Android id/type/product_name/address or null).
Format fields describe the app-facing PCM sink. They do not claim the earbud hardware ADC format.

Events:

- `audio_segment_start`: emitted after each actual AudioRecord start, including resume/recreation.
  `segment_file_frame_start` is the cumulative number of frames already read, including an unfinished
  PCM chunk. Start notification time is **not** the time of the first sample.
- `audio_timestamp_anchor`: `frame_position` is Android's frame coordinate since that start;
  `host_monotonic_ns` comes from `getTimestamp(TIMEBASE_BOOTTIME)`, not callback reception.
  `file_frame_position = segment_file_frame_start + frame_position` when mapping is available.
  Anchors are queued until their file position has been accepted by the PCM/WAV writer. The file
  coordinate excludes the WAV header and counts interleaved frames, not scalar channel samples.
  `mapping_status: anchored_assuming_no_overrun` is conditional; `continuity_verified: false` and
  `physical_input_latency_calibrated: false` must be preserved in analysis.
- `audio_timing_unavailable`: `reason` identifies unavailable platform timestamp or uncertain
  continuity. `invalidates_segment: true` means conservatively discard the entire identified
  segment's file mapping from `invalid_from_file_frame`; do not keep extrapolating earlier anchors.
  It is raised for native timestamp regression, possible buffer overrun, read error, read gap longer
  than native buffer capacity, or route movement with no exact PCM boundary. A transient timestamp
  API error has `invalidates_segment: false`; it is not proof of a discontinuity.
- `audio_frames_written`: after the first committed PCM chunk and approximately once per second.
  Shows receipt/write progress even if no Android timestamp is available. `progress_only` is not a
  sample-time anchor. `file_frames_written` is null for encoded formats without PCM-file coordinates.
- `audio_segment_end`: includes `file_frame_end_exclusive` (total read) and committed count. Partial
  chunks can be committed later, including after a restart; their original sample order is retained.
  Captured but never read frames are never mapped to the file.
- `audio_recording_end`: after encoder/container close, with `total_file_frames`,
  `total_pcm_frames_read`, and `write_error`. Errors invalidate completeness assumptions.

Stop finalization and events use the same native main-thread FIFO as the plugin method response.
For robust final retrieval, after `stop()` call MethodChannel `openwearables/audio_timing_control`,
method `snapshot`, arguments `{"recording_path": absoluteWavPath}`. It returns the latest event for
that path (normally `audio_recording_end`) or null. Deduplicate by `(record_id, event_sequence)`.
Only the latest event for each of 16 recent file paths is retained; event history is the caller's
responsibility. The legacy MediaRecorder backend has no sample anchors and emits no PCM events.

## Boundaries and validation

The mapping assumes no undetected upstream loss; Android's public AudioRecord API does not provide
a reliable public per-recording dropped-frame counter. Detection here is deliberately conservative,
not a certification of lossless acquisition. A live route change whose precise frame boundary is
unknown invalidates that segment. A stop/start or native recreation opens a fresh segment, preserving
cumulative WAV offsets. Do not fit across segments or through invalidated segments. Pauses create
real-time gaps despite contiguous PCM file indices.

No fallback synthesizes a sample timestamp from the filename, start callback or wall clock. Timestamp
polling is about once per second; interpolate only within a valid segment using the recorded anchors.
Physical cross-device timing accuracy still requires a common-stimulus experiment on the target phone.

References:

- [AudioRecord getTimestamp](https://developer.android.com/reference/android/media/AudioRecord#getTimestamp(android.media.AudioTimestamp,%20int)):
  earliest available capture-pipeline timestamp; stop/start resets the frame count.
- [AudioTimestamp TIMEBASE_BOOTTIME](https://developer.android.com/reference/android/media/AudioTimestamp#TIMEBASE_BOOTTIME):
  same timebase as SystemClock.elapsedRealtimeNanos, including suspend.
- [AudioTimestamp nanoTime](https://developer.android.com/reference/android/media/AudioTimestamp#nanoTime):
  estimated frame capture time, not calibrated acoustic onset time.

`PcmFrameTimelineTest` covers deferred commit, partial chunks across epochs, unread pending frames,
uncertain continuity, regression/recovery, missing timestamps, encoded formats, overrun suspicion and
duplicate timestamps. Native compilation and synthetic tests cannot replace S24 Ultra route validation.
