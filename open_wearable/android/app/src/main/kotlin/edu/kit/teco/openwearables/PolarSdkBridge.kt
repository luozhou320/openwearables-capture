package edu.kit.teco.openWearable

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.SystemClock
import android.util.Log
import com.polar.sdk.api.PolarBleApi
import com.polar.sdk.api.PolarBleApi.PolarDeviceDataType
import com.polar.sdk.api.PolarBleApiCallback
import com.polar.sdk.api.PolarBleApiDefaultImpl
import com.polar.sdk.api.PolarBleDisconnectInfo
import com.polar.sdk.api.PolarBleDisconnectReason
import com.polar.sdk.api.model.EcgSample
import com.polar.sdk.api.model.PolarDeviceInfo
import com.polar.sdk.api.model.PolarHealthThermometerData
import com.polar.sdk.api.model.PolarSensorSetting
import com.polar.sdk.api.model.PolarSensorSetting.SettingType
import com.polar.androidcommunications.api.ble.exceptions.BleCharacteristicNotificationNotEnabled
import com.polar.androidcommunications.api.ble.model.DisInfo
import com.polar.androidcommunications.api.ble.model.gatt.client.pmd.PmdMeasurementType
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.time.Instant
import java.time.ZoneId
import java.util.UUID

/** One owner for the official Polar SDK; emits batches without inventing beat times. */
class PolarSdkBridge(context: Context, messenger: BinaryMessenger) :
  MethodChannel.MethodCallHandler, EventChannel.StreamHandler {
  private val context = context.applicationContext
  private val methods = MethodChannel(messenger, "edu.kit.teco.openWearable/polar_sdk")
  private val events = EventChannel(messenger, "edu.kit.teco.openWearable/polar_sdk/events")
  private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
  private val deviceOps = Mutex()
  private var sink: EventChannel.EventSink? = null
  private var api: PolarBleApi? = null
  private var scan: Job? = null
  private var hr: Job? = null
  private var ecg: Job? = null
  private var acc: Job? = null
  private var streamStartup: Job? = null
  private var ecgBatch = 0
  private var accBatch = 0
  private var targetId: String? = null
  private var userDisconnect = false
  private var disconnectTimeout: Job? = null
  private var waveformStop: Job? = null
  private var closing = false
  private var connected = false
  private var onlineReady = false
  private var timeSetupReady = false
  private var deviceTimeSet: Boolean? = null
  private var timeSetup: Job? = null
  private var timeSetupTimeout: Job? = null
  private var connectionProbe: Job? = null
  private var reconnectJob: Job? = null
  private var linkResetAttempts = 0
  private var consecutivePairingRemoved = 0
  private var connectionSegment = 0
  private var streamsRequested = false
  private var streamRunId = 0
  private val waveformStates = mutableMapOf<String, String>()

  companion object {
    private const val SCAN_TIMEOUT_MS = 15_000L
    private const val TIME_SETUP_ATTEMPTS = 2
    private const val TIME_SETUP_TIMEOUT_MS = 10_000L
    private const val STREAM_START_ATTEMPTS = 3
    private const val STREAM_READY_TIMEOUT_MS = 25_000L
    private const val STREAM_COMMAND_TIMEOUT_MS = 15_000L
    // Polar H10 drops to a 480 ms (latency 1) BLE interval after 30 s idle and
    // takes ~10 s to negotiate back to 30 ms once PMD streaming starts.
    private const val STREAM_FIRST_SAMPLE_TIMEOUT_MS = 18_000L
    private const val MAX_LINK_RESET_ATTEMPTS = 1
    private val SDK_LOG_FILTER = Regex(
      "error|fail|timeout|disconnect|reconnect|state|pair|bond|mtu|phy|gatt|park|close|control point",
      RegexOption.IGNORE_CASE,
    )
  }

  init { methods.setMethodCallHandler(this); events.setStreamHandler(this) }
  override fun onListen(arguments: Any?, events: EventChannel.EventSink?) { sink = events }
  override fun onCancel(arguments: Any?) { sink = null }

  private fun emit(event: String, values: Map<String, Any?> = emptyMap()) {
    val observation = mapOf("event" to event, "device" to targetId,
      "connection_segment" to connectionSegment, "source" to "polar_sdk_8.3.0", "host_monotonic_ns" to SystemClock.elapsedRealtimeNanos(),
      "host_unix_ns" to System.currentTimeMillis() * 1_000_000L) + values
    scope.launch { sink?.success(observation) }
  }

  private fun streamDebug(message: String) {
    Log.i("PolarSdkBridge", "$message; connected=$connected, online=$onlineReady, " +
      "timeSet=$deviceTimeSet, requested=$streamsRequested, " +
      "startupActive=${streamStartup?.isActive == true}, ecgActive=${ecg?.isActive == true}, " +
      "accActive=${acc?.isActive == true}, stopActive=${waveformStop?.isActive == true}")
  }

  private fun client(): PolarBleApi {
    check(context.checkSelfPermission(Manifest.permission.BLUETOOTH_SCAN) == PackageManager.PERMISSION_GRANTED &&
      context.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED) {
      "Bluetooth scan and connect permissions are required."
    }
    api?.let { return it }
    val client = PolarBleApiDefaultImpl.defaultImplementation(context, setOf(
      PolarBleApi.PolarBleSdkFeature.FEATURE_HR,
      PolarBleApi.PolarBleSdkFeature.FEATURE_BATTERY_INFO,
      PolarBleApi.PolarBleSdkFeature.FEATURE_DEVICE_INFO,
      PolarBleApi.PolarBleSdkFeature.FEATURE_POLAR_ONLINE_STREAMING,
      PolarBleApi.PolarBleSdkFeature.FEATURE_POLAR_DEVICE_TIME_SETUP,
    ))
    client.setAutomaticReconnection(true)
    client.setApiLogger(object : PolarBleApi.PolarBleApiLogger {
      override fun message(str: String) {
        if (SDK_LOG_FILTER.containsMatchIn(str)) {
          Log.d("PolarSdkInternal", str.take(240))
        }
      }
    })
    client.setApiCallback(object : PolarBleApiCallback() {
      override fun blePowerStateChanged(powered: Boolean) {
        scope.launch { emit("power", mapOf("powered" to powered)) }
      }
      override fun deviceConnecting(polarDeviceInfo: PolarDeviceInfo) {
        scope.launch {
          if (targetId != polarDeviceInfo.deviceId || userDisconnect || closing) return@launch
          if (connected) {
            loseConnection("SDK entered a new connection attempt", inferred = true)
          }
          emit("connecting")
        }
      }
      override fun deviceConnected(polarDeviceInfo: PolarDeviceInfo) {
        scope.launch {
          if (targetId != polarDeviceInfo.deviceId || userDisconnect || closing) return@launch
          if (connected) return@launch
          reconnectJob?.cancel()
          reconnectJob = null
          disconnectTimeout?.cancel()
          disconnectTimeout = null
          consecutivePairingRemoved = 0
          connected = true
          connectionSegment++
          ecgBatch = 0
          accBatch = 0
          deviceTimeSet = null
          timeSetupReady = false
          onlineReady = false
          emit("connected", mapOf("name" to polarDeviceInfo.name,
            "connection_segment" to connectionSegment))
          Log.i("PolarSdkBridge", "H10 connected, segment=$connectionSegment")
          monitorConnection(client, polarDeviceInfo.deviceId, connectionSegment)
        }
      }
      override fun deviceDisconnected(polarDeviceInfo: PolarDeviceInfo, info: PolarBleDisconnectInfo) {
        scope.launch {
          if (targetId != polarDeviceInfo.deviceId) return@launch
          Log.i(
            "PolarSdkBridge",
            "SDK disconnect, reason=${info.reason}, action=${info.recoveryAction}, GATT=${info.gattStatus}",
          )
          if (userDisconnect) {
            reconnectJob?.cancel()
            reconnectJob = null
            clearConnection()
            finishDisconnect()
            return@launch
          }
          if (closing) return@launch
          if (connected) {
            loseConnection(
              info.toString(),
              disconnectReason = info.reason.name,
              gattStatus = info.gattStatus,
            )
          }
          if (info.reason == PolarBleDisconnectReason.PAIRING_INFORMATION_REMOVED) {
            consecutivePairingRemoved++
            if (consecutivePairingRemoved >= 2) {
              emit("error", mapOf(
                "message" to "Polar H10 pairing was rejected by Android. Unpair Polar H10 in phone Bluetooth settings and reconnect.",
              ))
            }
          } else {
            consecutivePairingRemoved = 0
          }
          // Polar SDK 8.3.0 treats GATT status 22 (e.g. Android gatt_rsp_timeout)
          // as terminal PAIRING_NEGOTIATION_FAILED and closes the session without
          // auto-reconnecting. Actively re-trigger connectToDevice so the UI never
          // hangs forever in "Reconnecting...".
          val sdkStoppedAutoReconnect =
            info.reason == PolarBleDisconnectReason.PAIRING_NEGOTIATION_FAILED ||
              info.reason == PolarBleDisconnectReason.PAIRING_INFORMATION_REMOVED
          if (consecutivePairingRemoved < 3) {
            scheduleReconnect(client, polarDeviceInfo.deviceId, immediate = sdkStoppedAutoReconnect)
          }
        }
      }
      override fun batteryLevelReceived(identifier: String, level: Int) {
        scope.launch {
          if (identifier != targetId || !connected || closing) return@launch
          emit("battery", mapOf("battery" to level))
        }
      }
      override fun disInformationReceived(identifier: String, uuid: UUID, value: String) {
        scope.launch {
          if (identifier != targetId || !connected || closing) return@launch
          emit("device_info", mapOf("uuid" to uuid.toString(), "value" to value))
        }
      }
      override fun disInformationReceived(identifier: String, disInfo: DisInfo) {
        scope.launch {
          if (identifier != targetId || !connected || closing) return@launch
          emit("device_info", mapOf("uuid" to "dis_info", "value" to disInfo.toString()))
        }
      }
      override fun htsNotificationReceived(identifier: String, data: PolarHealthThermometerData) {}
      override fun bleSdkFeatureReady(identifier: String, feature: PolarBleApi.PolarBleSdkFeature) {
        scope.launch {
          if (identifier != targetId || !connected || userDisconnect || closing) return@launch
          Log.i("PolarSdkBridge", "H10 feature ready: $feature, segment=$connectionSegment")
          if (feature == PolarBleApi.PolarBleSdkFeature.FEATURE_HR && hr?.isActive != true) {
            val hrSegment = connectionSegment
            hr = scope.launch {
              var receivedHr = false
              try {
                client.startHrStreaming(identifier).collect { data ->
                  if (!connected || targetId != identifier || connectionSegment != hrSegment) return@collect
                  if (!receivedHr && data.samples.isNotEmpty()) {
                    receivedHr = true
                    Log.i("PolarSdkBridge", "H10 heart-rate notifications received, segment=$connectionSegment")
                  }
                  emit("hr", mapOf("connection_segment" to hrSegment, "device" to identifier,
                    "samples" to data.samples.map { sample -> mapOf(
                    "bpm" to sample.hr, "rr_raw_1024" to sample.rrs, "rr_ms" to sample.rrsMs,
                    "rr_available" to sample.rrAvailable, "contact" to sample.contactStatus,
                    "contact_supported" to sample.contactStatusSupported,
                  ) }))
                }
              } catch (e: CancellationException) { throw e }
              catch (e: Exception) { emit("error", mapOf("stream" to "HR", "message" to e.toString(),
                "connection_segment" to hrSegment, "device" to identifier)) }
            }
          }
          if (feature == PolarBleApi.PolarBleSdkFeature.FEATURE_POLAR_ONLINE_STREAMING) {
            if (onlineReady) return@launch
            onlineReady = true
            emit("online_ready")
            val segment = connectionSegment
            if (!timeSetupReady && deviceTimeSet == null) {
              timeSetupTimeout = scope.launch {
                delay(10_000)
                if (!connected || userDisconnect || closing || connectionSegment != segment || timeSetupReady) return@launch
                deviceTimeSet = false
                emit("time_set", mapOf("ok" to false, "connection_segment" to segment,
                  "error" to "time_setup_feature_not_ready"))
                startStreamsIfRequested()
              }
            }
            startStreamsIfRequested()
          }
          if (feature == PolarBleApi.PolarBleSdkFeature.FEATURE_POLAR_DEVICE_TIME_SETUP &&
            !timeSetupReady && deviceTimeSet == null) {
            timeSetupReady = true
            timeSetupTimeout?.cancel()
            val segment = connectionSegment
            timeSetup = scope.launch { setDeviceTime(client, identifier, segment) }
          }
        }
      }
    })
    api = client
    return client
  }

  private fun monitorConnection(client: PolarBleApi, id: String, segment: Int) {
    connectionProbe?.cancel()
    connectionProbe = scope.launch {
      // A parked SDK session may not emit deviceDisconnected. Check the session
      // itself, since a notification subscription can change on an open link.
      while (connected && targetId == id && connectionSegment == segment) {
        delay(1_000)
        if (userDisconnect || closing) break
        val open = withTimeoutOrNull(1_500) {
          client.waitForConnection(id)
          true
        }
        if (open == null && connected && !userDisconnect && !closing &&
          targetId == id && connectionSegment == segment) {
          loseConnection("SDK BLE session did not return to open", inferred = true)
          scheduleReconnect(client, id, immediate = false)
          break
        }
      }
    }
  }

  private fun scheduleReconnect(client: PolarBleApi, id: String, immediate: Boolean) {
    reconnectJob?.cancel()
    reconnectJob = scope.launch {
      val delays = if (immediate) {
        longArrayOf(1_500L, 4_000L, 6_000L, 10_000L, 15_000L, 20_000L)
      } else {
        longArrayOf(12_000L, 10_000L, 15_000L, 20_000L, 20_000L, 30_000L)
      }
      var attempt = 0
      while (!connected && targetId == id && !userDisconnect && !closing &&
        consecutivePairingRemoved < 3) {
        val waitMs = if (attempt < delays.size) delays[attempt] else 30_000L
        delay(waitMs)
        if (connected || targetId != id || userDisconnect || closing ||
          consecutivePairingRemoved >= 3) break
        attempt++
        Log.i("PolarSdkBridge", "Re-triggering H10 connectToDevice, attempt=$attempt, immediate=$immediate")
        try {
          client.connectToDevice(id)
        } catch (e: CancellationException) {
          throw e
        } catch (e: Exception) {
          Log.w("PolarSdkBridge", "Reconnect attempt $attempt failed for $id", e)
        }
      }
    }
  }

  private suspend fun resetStalledLink(client: PolarBleApi, id: String, segment: Int) {
    if (!streamRequestActive(id, segment)) return
    Log.w("PolarSdkBridge", "Resetting stalled H10 BLE link, segment=$segment")
    loseConnection("Resetting stalled H10 BLE link", inferred = true)
    try {
      disconnectDevice(id)
    } catch (e: CancellationException) {
      throw e
    } catch (e: Exception) {
      Log.w("PolarSdkBridge", "Disconnect during stalled-link reset failed", e)
    }
    if (targetId == id && !userDisconnect && !closing) {
      scheduleReconnect(client, id, immediate = true)
    }
  }

  private fun clearConnection() {
    connected = false
    onlineReady = false
    timeSetupReady = false
    deviceTimeSet = null
    connectionProbe?.cancel()
    timeSetup?.cancel()
    timeSetupTimeout?.cancel()
    hr?.cancel()
    hr = null
    cancelWaveforms()
  }

  private fun loseConnection(
    reason: String,
    inferred: Boolean = false,
    disconnectReason: String? = null,
    gattStatus: Int? = null,
  ) {
    Log.w("PolarSdkBridge", "H10 lost, segment=$connectionSegment, inferred=$inferred, reason=$reason")
    clearConnection()
    emit(
      "connection_lost",
      mapOf("connection_segment" to connectionSegment, "reason" to reason) +
        (if (inferred) mapOf("inferred" to true) else emptyMap()) +
        (if (disconnectReason != null) mapOf("disconnect_reason" to disconnectReason) else emptyMap()) +
        (if (gattStatus != null) mapOf("gatt_status" to gattStatus) else emptyMap()),
    )
  }

  private suspend fun setDeviceTime(client: PolarBleApi, id: String, segment: Int) {
    var lastError: String? = null
    var lastRequested: java.time.ZonedDateTime? = null
    var lastZone = ZoneId.systemDefault()
    var lastMonoBefore = 0L
    var lastMonoAfter = 0L
    var lastUnixBefore = 0L
    var lastUnixAfter = 0L
    for (attempt in 1..TIME_SETUP_ATTEMPTS) {
      if (!connected || targetId != id || connectionSegment != segment) return
      val result = deviceOps.withLock {
        if (!connected || targetId != id || connectionSegment != segment) return
        val zone = ZoneId.systemDefault()
        val monoBefore = SystemClock.elapsedRealtimeNanos()
        val unixBefore = System.currentTimeMillis()
        val requested = Instant.ofEpochMilli(unixBefore).atZone(zone)
        val error = try {
          val completed = withTimeoutOrNull(TIME_SETUP_TIMEOUT_MS) {
            client.setLocalTime(id, requested.toLocalDateTime())
            true
          }
          if (completed == true) null else "time_setup_timeout"
        } catch (e: CancellationException) {
          throw e
        } catch (e: Exception) {
          e.toString()
        }
        val monoAfter = SystemClock.elapsedRealtimeNanos()
        val unixAfter = System.currentTimeMillis()
        lastError = error
        lastRequested = requested
        lastZone = zone
        lastMonoBefore = monoBefore
        lastMonoAfter = monoAfter
        lastUnixBefore = unixBefore
        lastUnixAfter = unixAfter
        error
      }
      if (result == null) break
      if (attempt < TIME_SETUP_ATTEMPTS && connected && targetId == id && connectionSegment == segment) {
        Log.w("PolarSdkBridge", "H10 clock setup attempt $attempt failed ($result), retrying, segment=$segment")
        delay(1_000)
      }
    }
    if (!connected || targetId != id || connectionSegment != segment) return
    val requested = lastRequested ?: return
    val error = lastError
    deviceTimeSet = error == null
    Log.i("PolarSdkBridge", "H10 clock setup, segment=$segment, ok=${error == null}")
    emit("time_set", mapOf(
      "ok" to (error == null), "requested_local" to requested.toLocalDateTime().toString(),
      "zone_id" to lastZone.id, "utc_offset_minutes" to requested.offset.totalSeconds / 60,
      "host_monotonic_ns_before" to lastMonoBefore, "host_monotonic_ns_after" to lastMonoAfter,
      "host_unix_ms_before" to lastUnixBefore, "host_unix_ms_after" to lastUnixAfter,
      "connection_segment" to segment,
      "command_duration_ns" to (lastMonoAfter - lastMonoBefore),
      "accuracy_verified" to false, "accuracy_ns" to null,
      "clock_domain" to "polar_local_time_since_2000",
    ) + if (error == null) emptyMap() else mapOf("error" to error))
    startStreamsIfRequested()
  }

  private fun streamState(
    id: String,
    segment: Int,
    run: Int,
    stream: String,
    state: String,
    details: Map<String, Any?> = emptyMap(),
  ) {
    if (targetId == id && connectionSegment == segment && streamRunId == run) {
      waveformStates[stream] = state
    }
    emit("stream_state", mapOf("device" to id, "connection_segment" to segment,
      "stream_run_id" to run, "stream" to stream, "state" to state) + details)
  }

  private fun streamRequestActive(id: String, segment: Int): Boolean =
    connected && targetId == id && connectionSegment == segment && streamsRequested &&
      !userDisconnect && !closing

  private fun startStreamsIfRequested() {
    streamDebug("Raw stream start check")
    val id = targetId ?: return
    if (!connected || !streamsRequested || userDisconnect || closing ||
      waveformStop?.isActive == true || streamStartup?.isActive == true ||
      ecg?.isActive == true || acc?.isActive == true) return
    val segment = connectionSegment
    streamStartup = scope.launch {
      var lastError: Exception? = null
      for (attempt in 1..STREAM_START_ATTEMPTS) {
        if (!streamRequestActive(id, segment)) return@launch
        val run = ++streamRunId
        val startedTypes = mutableSetOf<PmdMeasurementType>()
        waveformStates.clear()
        streamState(id, segment, run, "ECG", "starting", mapOf("attempt" to attempt))
        streamState(id, segment, run, "ACC", "starting", mapOf("attempt" to attempt))
        streamDebug("Starting raw streams, run=$run, attempt=$attempt")
        try {
          val client = client()
          waitForStreamReadiness(id, segment, run)
          val ecgFirstBatch = CompletableDeferred<Unit>()
          val accFirstBatch = CompletableDeferred<Unit>()
          streamDebug("Raw startup waiting for device operations lock")
          deviceOps.withLock {
            check(streamRequestActive(id, segment) && streamRunId == run) {
              "Raw stream request changed before startup."
            }
            streamDebug("Raw startup acquired device operations lock")
            val availableTypes = withTimeout(STREAM_COMMAND_TIMEOUT_MS) {
              client.getAvailableOnlineStreamDataTypes(id)
            }
            Log.i("PolarSdkBridge", "Available raw stream types: $availableTypes")
            // Query both stream settings before starting collectors so ACC's
            // querySettings never contends with ECG's startMeasurement mutex.
            val ecgSettings = streamSettings(
              client, id, segment, run, PolarDeviceDataType.ECG, availableTypes,
            )
            check(streamRequestActive(id, segment)) {
              "Raw stream request changed before ACC settings."
            }
            val accSettings = streamSettings(
              client, id, segment, run, PolarDeviceDataType.ACC, availableTypes,
            )
            check(streamRequestActive(id, segment)) {
              "Raw stream request changed before launching collectors."
            }
            startedTypes += PmdMeasurementType.ECG
            ecg = collectWaveform(
              id, segment, run, "ECG", { ecgBatch++ }, ecgFirstBatch,
              { client.startEcgStreaming(id, ecgSettings) },
            ) { data ->
              data.samples.filterIsInstance<EcgSample>().map {
                mapOf("timestamp_ns" to it.timeStamp, "uv" to it.voltage)
              }
            }
            startedTypes += PmdMeasurementType.ACC
            acc = collectWaveform(
              id, segment, run, "ACC", { accBatch++ }, accFirstBatch,
              { client.startAccStreaming(id, accSettings) },
            ) { data ->
              data.samples.map {
                mapOf("timestamp_ns" to it.timeStamp, "x_mg" to it.x, "y_mg" to it.y, "z_mg" to it.z)
              }
            }
          }
          withTimeout(STREAM_FIRST_SAMPLE_TIMEOUT_MS) {
            awaitAll(ecgFirstBatch, accFirstBatch)
          }
          linkResetAttempts = 0
          Log.i("PolarSdkBridge", "Raw stream startup succeeded, segment=$segment, run=$run, attempt=$attempt")
          return@launch
        } catch (e: Exception) {
          // TimeoutCancellationException is a CancellationException, but a stage
          // timeout is a recoverable attempt failure rather than owner cancellation.
          if (e is CancellationException && e !is TimeoutCancellationException) throw e
          lastError = e
          Log.w("PolarSdkBridge", "Raw stream startup attempt $attempt failed, run=$run", e)
          cleanupFailedStreamAttempt(id, startedTypes, e)
          if (!streamRequestActive(id, segment) || streamRunId != run) return@launch
          if (attempt < STREAM_START_ATTEMPTS) {
            val message = "Raw stream startup attempt $attempt of $STREAM_START_ATTEMPTS failed. Retrying."
            for (stream in listOf("ECG", "ACC")) {
              streamState(id, segment, run, stream, "delayed", mapOf(
                "message" to message,
                "recoverable" to true,
                "attempt" to attempt,
                "error" to e.toString(),
              ))
            }
            delay(750)
          }
        }
      }
      val run = streamRunId
      if (!streamRequestActive(id, segment)) return@launch
      val failure = lastError ?: IllegalStateException("Unknown H10 raw stream startup failure.")
      val linkLikelyWedged = failure is TimeoutCancellationException ||
        failure is BleCharacteristicNotificationNotEnabled ||
        deviceTimeSet == false
      if (linkLikelyWedged && linkResetAttempts < MAX_LINK_RESET_ATTEMPTS) {
        linkResetAttempts++
        val resetMessage = "Resetting stalled H10 BLE link and reconnecting…"
        for (stream in listOf("ECG", "ACC")) {
          streamState(id, segment, run, stream, "delayed", mapOf(
            "message" to resetMessage,
            "recoverable" to true,
          ))
        }
        val activeClient = client()
        scope.launch { resetStalledLink(activeClient, id, segment) }
        return@launch
      }
      val message = "H10 raw streams could not start after $STREAM_START_ATTEMPTS attempts: $failure"
      for (stream in listOf("ECG", "ACC")) {
        streamState(id, segment, run, stream, "failed", mapOf("message" to message))
      }
      emit("error", mapOf(
        "message" to message,
        "connection_segment" to segment,
        "stream" to "STARTUP",
        "stream_run_id" to run,
      ))
    }
  }

  private suspend fun waitForStreamReadiness(id: String, segment: Int, run: Int) =
    coroutineScope {
      val notice = launch {
        delay(3_000)
        if (streamRequestActive(id, segment) && streamRunId == run &&
          (!onlineReady || deviceTimeSet == null)) {
          val waitingFor = buildList {
            if (!onlineReady) add("online streaming")
            if (deviceTimeSet == null) add("clock setup")
          }
          for (stream in listOf("ECG", "ACC")) {
            streamState(id, segment, run, stream, "delayed", mapOf(
              "message" to "Waiting for H10 ${waitingFor.joinToString(" and ")}.",
              "recoverable" to true,
            ))
          }
        }
      }
      try {
        withTimeout(STREAM_READY_TIMEOUT_MS) {
          while (streamRequestActive(id, segment) && streamRunId == run &&
            (!onlineReady || deviceTimeSet == null)) {
            delay(100)
          }
        }
        check(streamRequestActive(id, segment) && streamRunId == run) {
          "Raw stream request changed while waiting for readiness."
        }
        check(onlineReady) { "H10 online streaming was not ready in time." }
        check(deviceTimeSet != null) { "H10 clock setup did not finish in time." }
      } finally {
        notice.cancel()
      }
    }

  private suspend fun cleanupFailedStreamAttempt(
    id: String,
    startedTypes: Set<PmdMeasurementType>,
    error: Exception,
  ) {
    val collectors = listOfNotNull(ecg, acc)
    collectors.forEach { it.cancel() }
    withTimeoutOrNull(2_000) { collectors.joinAll() }
    ecg = null
    acc = null
    if (!connected || targetId != id) return
    // Polar SDK 8.3.0's startStreaming flow already sends stopPmdStreaming()
    // asynchronously in its finally block when a collector is cancelled. Sending
    // duplicate api.stopStreaming() calls on top causes overlapping PMD control
    // point writes and Android 30 s gatt_rsp_timeout disconnects (GATT status 22).
    if (collectors.isNotEmpty()) {
      delay(1_500)
    }
    if (startedTypes.isNotEmpty() &&
      error.toString().contains("ALREADY_IN_STATE", ignoreCase = true)) {
      for (type in startedTypes) {
        if (!connected || targetId != id) return
        try {
          Log.w("PolarSdkBridge", "Clearing stale $type measurement after ALREADY_IN_STATE")
          api?.stopStreaming(id, type)
          delay(800)
        } catch (e: Exception) {
          Log.w("PolarSdkBridge", "Could not clear stale $type measurement", e)
        }
      }
    }
  }

  private suspend fun streamSettings(
    client: PolarBleApi,
    id: String,
    segment: Int,
    run: Int,
    type: PolarDeviceDataType,
    availableTypes: Set<PolarDeviceDataType>,
  ): PolarSensorSetting {
    check(type in availableTypes) { "${type.name} is not available on this device." }
    Log.i("PolarSdkBridge", "Requesting $type stream settings, segment=$segment, run=$run")
    val available = withTimeout(STREAM_COMMAND_TIMEOUT_MS) {
      client.requestStreamSettings(id, type)
    }
    Log.i("PolarSdkBridge", "Received $type stream settings, segment=$segment, run=$run")
    val selected = if (type == PolarDeviceDataType.ACC) {
      PolarSensorSetting(available.settings.mapValues { (key, values) ->
        val preferred = when (key) {
          SettingType.SAMPLE_RATE -> 200
          SettingType.RANGE -> 8
          else -> null
        }
        if (preferred != null && preferred in values) preferred else values.max()
      })
    } else {
      available.maxSettings()
    }
    emit("stream_settings", mapOf("device" to id, "stream" to type.name, "connection_segment" to segment,
      "stream_run_id" to run,
      "available" to available.settings.mapKeys { it.key.name }.mapValues { it.value.sorted() },
      "selected" to selected.settings.mapKeys { it.key.name }.mapValues { it.value.single() }))
    return selected
  }

  private fun <T> collectWaveform(
    id: String,
    segment: Int,
    run: Int,
    stream: String,
    nextBatch: () -> Int,
    firstBatch: CompletableDeferred<Unit>,
    data: () -> Flow<T>,
    samples: (T) -> List<Map<String, Any>>,
  ): Job = scope.launch {
    Log.i("PolarSdkBridge", "$stream collector created, segment=$segment, run=$run")
    var reason = "completed"
    var receivedFirstBatch = false
    val startedNs = SystemClock.elapsedRealtimeNanos()
    // Independent watchdogs let both collectors start without waiting for data.
    val startupWatchdog = launch {
      delay(3_000)
      if (!receivedFirstBatch && connected && targetId == id &&
        connectionSegment == segment && streamRunId == run && streamsRequested) {
        streamState(id, segment, run, stream, "delayed", mapOf(
          "message" to "Waiting for the first $stream samples.",
          "recoverable" to true,
          "waited_ns" to (SystemClock.elapsedRealtimeNanos() - startedNs),
        ))
      }
    }
    try {
      data().collect { batch ->
        val receivedMonotonicNs = SystemClock.elapsedRealtimeNanos()
        val receivedUnixNs = System.currentTimeMillis() * 1_000_000L
        val rows = samples(batch)
        if (rows.isNotEmpty() && connected && targetId == id &&
          connectionSegment == segment && streamRunId == run && streamsRequested) {
          if (!receivedFirstBatch) {
            receivedFirstBatch = true
            firstBatch.complete(Unit)
            Log.i("PolarSdkBridge", "$stream first batch received, segment=$segment, run=$run")
            startupWatchdog.cancel()
            streamState(id, segment, run, stream, "receiving", mapOf(
              "first_batch_wait_ns" to (receivedMonotonicNs - startedNs),
              "host_monotonic_ns" to receivedMonotonicNs,
              "host_unix_ns" to receivedUnixNs,
            ))
          }
          emit(stream.lowercase(), mapOf("device" to id, "connection_segment" to segment,
            "stream_run_id" to run, "batch_index" to nextBatch(),
            "host_monotonic_ns" to receivedMonotonicNs,
            "host_unix_ns" to receivedUnixNs, "samples" to rows))
        }
      }
      if (streamsRequested && connected && targetId == id &&
        connectionSegment == segment && streamRunId == run) {
        reason = "error"
        val message = "$stream stream ended while recording."
        firstBatch.completeExceptionally(IllegalStateException(message))
        streamState(id, segment, run, stream, "failed", mapOf("message" to message))
        emit("error", mapOf("device" to id, "stream" to stream,
          "connection_segment" to segment, "stream_run_id" to run, "message" to message))
      }
    } catch (e: CancellationException) {
      reason = "cancelled"
      throw e
    } catch (e: Exception) {
      Log.e("PolarSdkBridge", "$stream collector failed, segment=$segment, run=$run", e)
      if (streamsRequested && connected && targetId == id && connectionSegment == segment && streamRunId == run) {
        reason = "error"
        firstBatch.completeExceptionally(e)
        streamState(id, segment, run, stream, "failed", mapOf("message" to e.toString()))
        emit("error", mapOf("device" to id, "stream" to stream,
          "connection_segment" to segment, "stream_run_id" to run, "message" to e.toString()))
      } else {
        reason = "stopped"
      }
    } finally {
      startupWatchdog.cancel()
      if (reason != "error") {
        streamState(id, segment, run, stream, "stopped", mapOf(
          "reason" to reason, "received_first_batch" to receivedFirstBatch,
        ))
      }
      emit("stream_stopped", mapOf("device" to id, "stream" to stream,
        "connection_segment" to segment, "stream_run_id" to run, "reason" to reason))
    }
  }

  private fun cancelWaveforms() {
    streamStartup?.cancel()
    ecg?.cancel()
    acc?.cancel()
    streamStartup = null
    ecg = null
    acc = null
  }

  private fun stopWaveforms(): Job {
    streamsRequested = false
    waveformStop?.takeIf { it.isActive }?.let { return it }
    val stoppedId = targetId
    val stoppedSegment = connectionSegment
    val stoppedRun = streamRunId
    val job = scope.launch(start = CoroutineStart.LAZY) {
      // Let an in-flight start command settle before cancelling its collector.
      val startup = streamStartup
      if (withTimeoutOrNull(7_000) { startup?.join(); true } == null) startup?.cancel()
      val collectors = listOfNotNull(ecg, acc)
      collectors.forEach { it.cancel() }
      withTimeoutOrNull(2_000) { collectors.joinAll() }
      streamStartup = null
      ecg = null
      acc = null
      if (stoppedId != null && targetId == stoppedId &&
        connectionSegment == stoppedSegment && streamRunId == stoppedRun) {
        for ((stream, state) in waveformStates.toMap()) {
          if (state != "stopped" && state != "failed") {
            streamState(stoppedId, stoppedSegment, stoppedRun, stream, "stopped",
              mapOf("reason" to "cancelled", "received_first_batch" to (state == "receiving")))
          }
        }
      }
      // SDK 8.3.0 sends stopMeasurement in its own scope, with no completion callback.
      if (collectors.isNotEmpty() && connected) delay(1_000)
    }
    waveformStop = job
    job.start()
    return job
  }

  private fun finishDisconnect(inferred: Boolean = false) {
    val id = targetId ?: return
    disconnectTimeout?.cancel()
    connected = false
    onlineReady = false
    targetId = null
    emit("disconnected", if (inferred) mapOf("device" to id, "inferred" to true)
      else mapOf("device" to id))
  }

  private suspend fun disconnectDevice(id: String) {
    deviceOps.withLock {
      if (targetId == id) api?.disconnectFromDevice(id)
    }
  }

  override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
    try {
      when (call.method) {
        "scan" -> {
          val client = client()
          scan?.cancel()
          scan = scope.launch {
            emit("scan_started")
            try {
              withTimeoutOrNull(SCAN_TIMEOUT_MS) {
                client.searchForDevice().collect { device ->
                  if (device.name.startsWith("Polar H10", ignoreCase = true)) {
                    emit("found", mapOf("device" to device.deviceId, "name" to device.name,
                      "rssi" to device.rssi, "connectable" to device.isConnectable))
                  }
                }
              }
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) { emit("error", mapOf("message" to e.toString())) }
            finally { emit("scan_stopped") }
          }
          result.success(null)
        }
        "connect" -> {
          check(targetId == null) { "Disconnect the current Polar device first." }
          val id = requireNotNull(call.argument<String>("device"))
          scan?.cancel()
          reconnectJob?.cancel()
          reconnectJob = null
          linkResetAttempts = 0
          consecutivePairingRemoved = 0
          targetId = id
          userDisconnect = false
          try { client().connectToDevice(id) } catch (e: Exception) { targetId = null; throw e }
          result.success(null)
        }
        "disconnect" -> {
          scan?.cancel()
          reconnectJob?.cancel()
          reconnectJob = null
          val id = targetId
          if (id == null || userDisconnect) {
            result.success(null)
            return
          }
          userDisconnect = true
          timeSetup?.cancel()
          timeSetupTimeout?.cancel()
          hr?.cancel()
          hr = null
          val stopped = stopWaveforms()
          scope.launch {
            try {
              stopped.join()
              disconnectDevice(id)
              if (targetId == id) {
                disconnectTimeout = scope.launch {
                  delay(2_000)
                  if (userDisconnect && targetId == id) finishDisconnect(inferred = true)
                }
              }
              result.success(null)
            } catch (e: CancellationException) {
              throw e
            } catch (e: Exception) {
              userDisconnect = false
              result.error("polar_sdk", e.message, null)
            }
          }
        }
        "setRecording" -> {
          streamDebug("setRecording(${call.argument<Boolean>("streams") == true}) received")
          if (call.argument<Boolean>("streams") == true) {
            streamsRequested = true
            scope.launch {
              waveformStop?.join()
              streamDebug("setRecording stop join completed")
              startStreamsIfRequested()
              result.success(null)
            }
          } else {
            val stopped = stopWaveforms()
            scope.launch {
              stopped.join()
              result.success(null)
            }
          }
        }
        else -> result.notImplemented()
      }
    } catch (error: Exception) { result.error("polar_sdk", error.message, null) }
  }

  fun close() {
    if (closing) return
    closing = true
    userDisconnect = true
    methods.setMethodCallHandler(null)
    events.setStreamHandler(null)
    sink = null
    scan?.cancel()
    reconnectJob?.cancel()
    reconnectJob = null
    connectionProbe?.cancel()
    hr?.cancel()
    timeSetup?.cancel()
    timeSetupTimeout?.cancel()
    disconnectTimeout?.cancel()
    val stopped = stopWaveforms()
    scope.launch {
      try {
        stopped.join()
        targetId?.let { id -> disconnectDevice(id) }
      } catch (e: Exception) {
        android.util.Log.w("PolarSdkBridge", "Could not disconnect Polar during close", e)
      } finally {
        scope.cancel()
        api?.shutDown()
        api = null
      }
    }
  }
}
