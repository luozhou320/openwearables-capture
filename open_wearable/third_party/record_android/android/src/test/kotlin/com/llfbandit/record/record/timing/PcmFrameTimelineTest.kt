package com.llfbandit.record.record.timing

import org.junit.Assert.*
import org.junit.Test

class PcmFrameTimelineTest {
  private val events = mutableListOf<Map<String, Any?>>()
  private fun timeline(channels: Int = 1, passthrough: Boolean = true) =
    PcmFrameTimeline(48000, channels, passthrough, events::add)
  private fun anchors() = events.filter { it["event"] == "audio_timestamp_anchor" }

  @Test fun anchorWaitsUntilItsFrameIsWritten() {
    val t = timeline()
    t.start(100, null, 1000)
    t.read(500)
    t.timestamp(400, 200, 300, null, 1000)
    assertTrue(anchors().isEmpty())
    t.commit(1000, 400)
    assertEquals(400L, anchors().single()["file_frame_position"])
    assertEquals(500L, anchors().single()["file_frames_written"])
    assertEquals(200L, anchors().single()["host_monotonic_ns"])
  }

  @Test fun partialChunkAcrossRestartKeepsCumulativeFileOffset() {
    val t = timeline(channels = 2)
    t.start(100, null, 1000)
    t.read(50) // Partial chunk survives pause and AudioRecord recreation.
    t.end(200, "capture_stopped")
    t.start(1000, null, 1000)
    t.read(70)
    t.timestamp(60, 1100, 1200, null, 1000)
    t.commit(120 * 4, 1300)
    val a = anchors().single()
    assertEquals(1, a["segment"])
    assertEquals(50L, a["segment_file_frame_start"])
    assertEquals(110L, a["file_frame_position"])
    assertEquals(120L, a["file_frames_written"])
  }

  @Test fun capturedButUnreadTimestampCannotBecomeAFileAnchor() {
    val t = timeline()
    t.start(100, null, 1000)
    t.read(100)
    t.timestamp(200, 200, 300, null, 1000)
    t.end(400, "capture_stopped")
    t.start(500, null, 1000)
    t.read(300)
    t.commit(800, 600)
    assertTrue(anchors().isEmpty())
  }

  @Test fun unreadPendingAnchorIsDiscardedOnPossibleOverrun() {
    val t = timeline()
    t.start(100, null, 1000)
    t.read(100)
    t.timestamp(80, 200, 300, null, 1000)
    t.invalidate("read_gap_exceeds_native_buffer", 400)
    t.commit(200, 500)
    assertTrue(anchors().isEmpty())
    t.timestamp(100, 600, 700, null, 1000)
    assertNull(anchors().single()["file_frame_position"])
    assertEquals("unanchored", anchors().single()["mapping_status"])
  }

  @Test fun nativeTimestampRegressionInvalidatesMappingUntilNewEpoch() {
    val t = timeline()
    t.start(100, null, 1000)
    t.read(300)
    t.commit(600, 200)
    t.timestamp(100, 250, 300, null, 1000)
    t.timestamp(80, 400, 500, null, 1000)
    assertNull(anchors().last()["file_frame_position"])
    t.end(600, "stop")
    t.start(700, null, 1000)
    t.read(50)
    t.commit(100, 800)
    t.timestamp(40, 850, 900, null, 1000)
    assertEquals(340L, anchors().last()["file_frame_position"])
  }

  @Test fun progressAndFinalCountExistWithoutAnyTimestamp() {
    val t = timeline()
    t.start(100, null, 1000)
    t.unavailable("android_audio_timestamp_status_-3", 200)
    t.read(120)
    t.commit(240, 300)
    assertEquals(120L, events.first { it["event"] == "audio_frames_written" }["file_frames_written"])
    t.finish(400, null)
    assertEquals("audio_recording_end", events.last()["event"])
    assertEquals(120L, events.last()["total_file_frames"])
    assertNull(events.last()["host_monotonic_ns"])
    assertTrue(events.all { it.containsKey("file_frames_written") })
  }

  @Test fun encodedFormatsNeverClaimPcmFileFramePosition() {
    val t = timeline(passthrough = false)
    t.start(100, null, 1000)
    t.read(100)
    t.commit(200, 200)
    t.timestamp(80, 250, 300, null, 1000)
    t.finish(400, null)
    assertNull(anchors().single()["file_frame_position"])
    assertNull(events.last()["total_file_frames"])
  }

  @Test fun excessiveCaptureLeadInvalidatesMapping() {
    val t = timeline()
    t.start(100, null, 1000)
    t.read(100)
    t.commit(200, 200)
    t.timestamp(2000, 250, 300, null, 1000)
    assertEquals("possible_audio_buffer_overrun", anchors().single()["reason"])
    assertNull(anchors().single()["file_frame_position"])
  }

  @Test fun duplicateTimestampIsNotEmittedTwice() {
    val t = timeline()
    t.start(100, null, 1000)
    t.read(100)
    t.commit(200, 200)
    t.timestamp(80, 250, 300, null, 1000)
    t.timestamp(80, 250, 400, null, 1000)
    assertEquals(1, anchors().size)
  }
}
