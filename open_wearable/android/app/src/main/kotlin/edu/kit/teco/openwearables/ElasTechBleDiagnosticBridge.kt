package edu.kit.teco.openWearable

import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.UUID

/** Read-only ElasTech GATT exploration plus notification capture. */
@SuppressLint("MissingPermission")
class ElasTechBleDiagnosticBridge(private val context: Context) :
    MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler {
    companion object {
        const val METHODS = "edu.kit.teco.openWearable/elastech_ble_diagnostic"
        const val EVENTS = "edu.kit.teco.openWearable/elastech_ble_diagnostic/events"
        val SERVICE_UUID: UUID = UUID.fromString("0000ffe0-0000-1000-8000-00805f9b34fb")
        val NOTIFY_UUID: UUID = UUID.fromString("0000ffe1-0000-1000-8000-00805f9b34fb")
        val CCCD_UUID: UUID = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val bluetoothAdapter: BluetoothAdapter? =
        (context.getSystemService(Context.BLUETOOTH_SERVICE) as BluetoothManager).adapter
    private var events: EventChannel.EventSink? = null
    private var scanCallback: ScanCallback? = null
    private var gatt: BluetoothGatt? = null
    private var connectionSegment = 0
    private var notificationIndex = 0L
    private var notificationReady = false
    private var pendingConnectName: String? = null
    private var disposed = false

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "scan" -> {
                    startScan()
                    result.success(null)
                }
                "stopScan" -> {
                    pendingConnectName = null
                    stopScan()
                    result.success(null)
                }
                "connect" -> {
                    val address = call.argument<String>("device")
                    if (address == null) {
                        result.error("bad_args", "Missing device address", null)
                    } else {
                        connect(address)
                        result.success(null)
                    }
                }
                "connectNamed" -> {
                    val name = call.argument<String>("name")
                    if (name.isNullOrEmpty()) {
                        result.error("bad_args", "Missing advertised device name", null)
                    } else {
                        connectNamed(name)
                        result.success(null)
                    }
                }
                "disconnect" -> {
                    disconnect()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (error: SecurityException) {
            result.error("permission", "Bluetooth permission was denied", error.message)
        } catch (error: Exception) {
            result.error("bluetooth", error.message ?: "Bluetooth operation failed", null)
        }
    }

    private fun adapter(): BluetoothAdapter {
        return bluetoothAdapter ?: throw IllegalStateException("Bluetooth is unavailable")
    }

    private fun startScan() {
        if (!adapter().isEnabled) throw IllegalStateException("Bluetooth is disabled")
        stopScan()
        val callback = object : ScanCallback() {
            override fun onScanResult(callbackType: Int, result: ScanResult) {
                val name = result.device.name
                emit(
                    "found",
                    mapOf(
                        "device" to result.device.address,
                        "name" to name,
                        "rssi" to result.rssi,
                        "advertisement_hex" to (result.scanRecord?.bytes?.toHex() ?: ""),
                    ),
                )
                if (name != null && name == pendingConnectName) {
                    pendingConnectName = null
                    stopScan()
                    connect(result.device.address)
                }
            }

            override fun onBatchScanResults(results: MutableList<ScanResult>) {
                for (result in results) onScanResult(0, result)
            }

            override fun onScanFailed(errorCode: Int) {
                scanCallback = null
                val namedConnectFailed = pendingConnectName != null
                pendingConnectName = null
                emit("scan_stopped", mapOf("error_code" to errorCode))
                emit("error", mapOf("message" to "Bluetooth scan failed: $errorCode"))
                if (namedConnectFailed) {
                    emit(
                        "connect_failed",
                        mapOf("message" to "Bluetooth scan failed: $errorCode"),
                    )
                }
            }
        }
        scanCallback = callback
        val settings = ScanSettings.Builder()
            .setScanMode(ScanSettings.SCAN_MODE_BALANCED)
            .build()
        adapter().bluetoothLeScanner.startScan(null, settings, callback)
        emit("scan_started")
        mainHandler.postDelayed({
            if (!disposed && scanCallback === callback) {
                val connectTimedOut = pendingConnectName != null
                pendingConnectName = null
                stopScan()
                if (connectTimedOut) {
                    emit(
                        "connect_failed",
                        mapOf("message" to "ElasTech belt was not found within 15 seconds"),
                    )
                }
            }
        }, 15_000L)
    }

    private fun stopScan() {
        val callback = scanCallback ?: return
        scanCallback = null
        adapter().bluetoothLeScanner.stopScan(callback)
        emit("scan_stopped")
    }

    private fun connectNamed(name: String) {
        if (gatt != null || pendingConnectName != null) {
            throw IllegalStateException("Disconnect the diagnostic device first")
        }
        emit("connect_named", mapOf("name" to name))
        pendingConnectName = name
        try {
            startScan()
        } catch (error: Exception) {
            pendingConnectName = null
            throw error
        }
    }

    private fun connect(address: String) {
        if (gatt != null) throw IllegalStateException("Disconnect the diagnostic device first")
        pendingConnectName = null
        stopScan()
        notificationIndex = 0
        notificationReady = false
        val segment = ++connectionSegment
        emit("connecting", mapOf("device" to address), segment)
        val device = adapter().getRemoteDevice(address)
        gatt = device.connectGatt(context, false, gattCallback, BluetoothDevice.TRANSPORT_LE)
            ?: throw IllegalStateException("Could not start Bluetooth connection")
    }

    private fun disconnect() {
        pendingConnectName = null
        stopScan()
        val current = gatt ?: return
        gatt = null
        notificationReady = false
        current.disconnect()
        current.close()
        emit("disconnected")
    }

    private val gattCallback = object : BluetoothGattCallback() {
        override fun onConnectionStateChange(current: BluetoothGatt, status: Int, newState: Int) {
            if (current != gatt) return
            emit(
                "connection_state",
                mapOf("status" to status, "state" to newState),
            )
            when (newState) {
                BluetoothProfile.STATE_CONNECTED -> {
                    if (!current.requestMtu(512)) current.discoverServices()
                }
                BluetoothProfile.STATE_DISCONNECTED -> {
                    gatt = null
                    notificationReady = false
                    current.close()
                    emit("disconnected")
                }
            }
        }

        override fun onMtuChanged(current: BluetoothGatt, mtu: Int, status: Int) {
            if (current != gatt) return
            emit("mtu", mapOf("mtu" to mtu, "status" to status))
            current.discoverServices()
        }

        override fun onServicesDiscovered(current: BluetoothGatt, status: Int) {
            if (current != gatt) return
            if (status != BluetoothGatt.GATT_SUCCESS) {
                emit("error", mapOf("message" to "GATT discovery failed: $status"))
                return
            }
            val services = current.services.map { service ->
                mapOf(
                    "uuid" to service.uuid.toString(),
                    "characteristics" to service.characteristics.map { characteristic ->
                        mapOf(
                            "uuid" to characteristic.uuid.toString(),
                            "properties" to characteristic.properties,
                            "descriptors" to characteristic.descriptors.map { it.uuid.toString() },
                        )
                    },
                )
            }
            emit("services", mapOf("services" to services))
            enableNotifications(current)
        }

        private fun enableNotifications(current: BluetoothGatt) {
            val characteristic = current.getService(SERVICE_UUID)
                ?.getCharacteristic(NOTIFY_UUID)
            if (characteristic == null) {
                emit("error", mapOf("message" to "ElasTech FFE0/FFE1 notification was not found"))
                return
            }
            val descriptor = characteristic.getDescriptor(CCCD_UUID)
            if (descriptor == null) {
                emit("error", mapOf("message" to "FFE1 notification descriptor was not found"))
                return
            }
            if (!current.setCharacteristicNotification(characteristic, true)) {
                emit("error", mapOf("message" to "Could not enable local FFE1 notifications"))
                return
            }
            descriptor.value = BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
            if (!current.writeDescriptor(descriptor)) {
                emit("error", mapOf("message" to "Could not write the FFE1 notification descriptor"))
                return
            }
            emit("notification_enabling")
        }

        override fun onDescriptorWrite(
            current: BluetoothGatt,
            descriptor: BluetoothGattDescriptor,
            status: Int,
        ) {
            if (current != gatt || descriptor.uuid != CCCD_UUID) return
            notificationReady = status == BluetoothGatt.GATT_SUCCESS
            emit("notification_ready", mapOf("ok" to notificationReady, "status" to status))
        }

        @Deprecated("Used before Android 13")
        override fun onCharacteristicChanged(
            current: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
        ) {
            recordNotification(current, characteristic, characteristic.value ?: ByteArray(0))
        }

        override fun onCharacteristicChanged(
            current: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            value: ByteArray,
        ) {
            recordNotification(current, characteristic, value)
        }

        private fun recordNotification(
            current: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            value: ByteArray,
        ) {
            val hostMonotonicNs = SystemClock.elapsedRealtimeNanos()
            val hostUnixNs = System.currentTimeMillis() * 1_000_000L
            if (current != gatt || !notificationReady) return
            val index = ++notificationIndex
            emit(
                "notification",
                mapOf(
                    "notification_index" to index,
                    "characteristic" to characteristic.uuid.toString(),
                    "raw_hex" to value.toHex(),
                    "byte_count" to value.size,
                ),
                hostMonotonicNs = hostMonotonicNs,
                hostUnixNs = hostUnixNs,
            )
        }
    }

    private fun event(
        kind: String,
        segment: Int,
        hostMonotonicNs: Long,
        hostUnixNs: Long,
    ): MutableMap<String, Any?> {
        return mutableMapOf(
            "event" to kind,
            "host_monotonic_ns" to hostMonotonicNs,
            "host_unix_ns" to hostUnixNs,
            "connection_segment" to segment,
        )
    }

    private fun emit(
        kind: String,
        fields: Map<String, Any?> = emptyMap(),
        segment: Int = connectionSegment,
        hostMonotonicNs: Long = SystemClock.elapsedRealtimeNanos(),
        hostUnixNs: Long = System.currentTimeMillis() * 1_000_000L,
    ) {
        if (disposed) return
        val event = event(kind, segment, hostMonotonicNs, hostUnixNs).apply {
            putAll(fields)
        }
        mainHandler.post {
            if (!disposed) events?.success(event)
        }
    }

    override fun onListen(arguments: Any?, sink: EventChannel.EventSink) {
        events = sink
    }

    override fun onCancel(arguments: Any?) {
        events = null
    }

    fun dispose() {
        if (disposed) return
        disposed = true
        pendingConnectName = null
        try {
            stopScan()
        } catch (_: Exception) {
        }
        val current = gatt
        gatt = null
        try {
            current?.disconnect()
            current?.close()
        } catch (_: Exception) {
        }
        events = null
    }
}

private fun ByteArray.toHex(): String = joinToString("") { "%02x".format(it) }
