package com.llfbandit.record.record.timing

import com.llfbandit.record.record.util.MainThread
import io.flutter.plugin.common.EventChannel

/** Research metadata only. Subscribe before starting a recorder; events are never replayed. */
object AudioTimingEvents : EventChannel.StreamHandler {
  const val CHANNEL = "openwearables/audio_timing"
  private val latestByPath = linkedMapOf<String, Map<String, Any?>>()
  private var sink: EventChannel.EventSink? = null

  override fun onListen(arguments: Any?, events: EventChannel.EventSink?) { sink = events }
  override fun onCancel(arguments: Any?) { sink = null }
  fun detach() { sink = null }
  fun snapshot(path: String): Map<String, Any?>? = latestByPath[path]
  fun emit(event: Map<String, Any?>) { MainThread.post {
    (event["recording_path"] as? String)?.let { path ->
      latestByPath[path] = event
      while (latestByPath.size > 16) latestByPath.remove(latestByPath.keys.first())
    }
    sink?.success(event)
  } }
}
