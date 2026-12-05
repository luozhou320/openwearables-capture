package com.llfbandit.record.record.timing

/**
 * Maps Android's frame coordinate to accepted PCM frames. It never uses a file name or the time
 * startRecording returned as sample time. Counters survive partial chunks, pause and recreation.
 * Android does not expose a reliable public overrun counter: continuity is explicitly conditional.
 */
class PcmFrameTimeline(
  private val sampleRate: Int,
  private val channels: Int,
  private val passthrough: Boolean,
  private val emit: (Map<String, Any?>) -> Unit,
) {
  private data class Pending(val frame: Long, val event: Map<String, Any?>)
  private val pending = mutableListOf<Pending>()
  var readFrames = 0L; private set
  var writtenFrames = 0L; private set
  var segment = -1; private set
  private var segmentStart = 0L
  private var segmentRead = 0L
  private var active = false
  private var invalidReason: String? = null
  private var lastFrame: Long? = null
  private var lastTime: Long? = null
  private var lastUnavailable: String? = null
  private var lastProgressFrames = 0L

  fun start(now: Long, route: Map<String, Any?>?, bufferFrames: Int) {
    if (active) end(now, "restart")
    segment++
    segmentStart = readFrames
    segmentRead = 0
    active = true
    invalidReason = if (passthrough) null else "encoded_format_has_no_pcm_file_frame_mapping"
    lastFrame = null
    lastTime = null
    lastUnavailable = null
    emit(base("audio_segment_start", now) + mapOf(
      "segment_file_frame_start" to segmentStart, "actual_route" to route,
      "native_buffer_frames" to bufferFrames, "mapping_status" to "unanchored",
      "reason" to "awaiting_android_audio_timestamp"))
  }

  fun read(frameCount: Long) {
    check(frameCount >= 0)
    readFrames += frameCount
    segmentRead += frameCount
  }

  fun commit(byteCount: Int, now: Long) {
    if (byteCount % (channels * 2) != 0) {
      invalidate("partial_pcm_frame_written", now)
      return
    }
    writtenFrames += byteCount / (channels * 2)
    check(writtenFrames <= readFrames) { "Cannot commit PCM that was not read" }
    val ready = pending.filter { it.frame <= writtenFrames }
    pending.removeAll(ready.toSet())
    ready.forEach { emit(it.event + mapOf("committed_file_frames" to writtenFrames,
      "file_frames_written" to if (passthrough) writtenFrames else null)) }
    if (lastProgressFrames == 0L || writtenFrames - lastProgressFrames >= sampleRate) {
      lastProgressFrames = writtenFrames
      emit(base("audio_frames_written", now) + mapOf(
        "mapping_status" to "progress_only", "reason" to "not_a_sample_timestamp"))
    }
  }

  fun timestamp(frame: Long, hostNs: Long, observedNs: Long,
                route: Map<String, Any?>?, capacityFrames: Long) {
    if (!active) return
    val previousFrame = lastFrame
    val previousTime = lastTime
    if (frame < 0 || hostNs <= 0 || hostNs > observedNs) {
      unavailable("invalid_android_audio_timestamp", observedNs)
      return
    }
    if (previousFrame != null && (frame < previousFrame || hostNs < previousTime!!)) {
      invalidate("android_timestamp_regressed", observedNs)
    }
    // A timestamp ahead of all frames delivered by more than the native buffer means the
    // consumed-frame counter cannot safely be assumed to preserve Android's frame coordinate.
    if (frame - segmentRead > capacityFrames) {
      invalidate("possible_audio_buffer_overrun", observedNs)
    }
    lastFrame = frame
    lastTime = hostNs
    if (frame == previousFrame && hostNs == previousTime) return
    val reason = invalidReason
    val fileFrame = if (reason == null) segmentStart + frame else null
    val event = base("audio_timestamp_anchor", observedNs) + mapOf(
      "frame_position" to frame, "host_monotonic_ns" to hostNs,
      "file_frame_position" to fileFrame, "actual_route" to route,
      "mapping_status" to if (reason == null) "anchored_assuming_no_overrun" else "unanchored",
      "reason" to reason, "continuity_verified" to false,
      "physical_input_latency_calibrated" to false)
    if (fileFrame == null || fileFrame <= writtenFrames) {
      emit(event + ("committed_file_frames" to writtenFrames))
    } else {
      // At most one pending anchor per capture period is needed; keep bounded memory even
      // when a platform reports unreasonable frame positions.
      pending.add(Pending(fileFrame, event))
      if (pending.size > 16) pending.removeAt(0)
    }
    lastUnavailable = null
  }

  fun unavailable(reason: String, now: Long, invalidatesSegment: Boolean = false) {
    if (lastUnavailable == reason) return
    lastUnavailable = reason
    emit(base("audio_timing_unavailable", now) + mapOf(
      "mapping_status" to "unanchored", "reason" to reason,
      "invalidates_segment" to invalidatesSegment,
      "invalid_from_file_frame" to if (invalidatesSegment) segmentStart else null))
  }

  fun invalidate(reason: String, now: Long) {
    if (invalidReason != null) return
    invalidReason = reason
    // Retain raw prior evidence, but consumers must conservatively discard this segment's
    // mapping. Uncommitted anchors cannot be trusted once continuity is in question.
    pending.removeAll { it.event["segment"] == segment }
    unavailable(reason, now, invalidatesSegment = true)
  }

  fun end(now: Long, reason: String) {
    if (!active) return
    active = false
    // Captured frames that never reached read() must not become file anchors.
    pending.removeAll { it.event["segment"] == segment && it.frame > readFrames }
    emit(base("audio_segment_end", now) + mapOf(
      "segment_file_frame_start" to segmentStart, "file_frame_end_exclusive" to readFrames,
      "committed_file_frames" to writtenFrames, "reason" to reason,
      "mapping_status" to if (invalidReason == null) "conditional" else "unanchored"))
  }

  fun finish(now: Long, error: String?) {
    end(now, "recording_end")
    pending.clear()
    emit(base("audio_recording_end", now) + mapOf(
      "total_file_frames" to if (passthrough) writtenFrames else null,
      "total_pcm_frames_read" to readFrames, "write_error" to error,
      "mapping_status" to "see_segment_anchors"))
  }

  private fun base(event: String, now: Long): Map<String, Any?> = mapOf(
    "event" to event, "segment" to segment,
    "observed_host_monotonic_ns" to now, "timebase" to "android_elapsed_realtime_nanos",
    "sample_rate_hz" to sampleRate, "channel_count" to channels,
    "encoding" to "pcm_s16le", "segment_file_frame_start" to segmentStart,
    "file_frames_written" to if (passthrough) writtenFrames else null)
}
