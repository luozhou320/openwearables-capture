package edu.kit.teco.openWearable

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Bundle
import android.os.IBinder
import android.os.PowerManager
import android.os.ResultReceiver

/** Keeps an explicitly started BLE/USB capture alive while the screen is off. */
class ResearchRecordingService : Service() {
  private var wakeLock: PowerManager.WakeLock? = null
  override fun onBind(intent: Intent?): IBinder? = null

  // The lock is bounded by the user-controlled service lifetime and released
  // on failed startup, explicit stop, or service destruction.
  @SuppressLint("WakelockTimeout")
  override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
    @Suppress("DEPRECATION")
    val receiver = intent?.getParcelableExtra<ResultReceiver>("result")
    try {
      val channelId = "research_recording"
      val manager = getSystemService(NotificationManager::class.java)
      val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
        manager.createNotificationChannel(
          NotificationChannel(channelId, "Wearable recording", NotificationManager.IMPORTANCE_LOW),
        )
        Notification.Builder(this, channelId)
      } else {
        @Suppress("DEPRECATION")
        Notification.Builder(this)
      }
      val openApp = PendingIntent.getActivity(
        this, 1, Intent(this, MainActivity::class.java),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
      )
      val notification = builder
        .setSmallIcon(android.R.drawable.ic_menu_save)
        .setContentTitle("OpenWearables is recording sensors")
        .setContentText("Open the app to stop recording.")
        .setContentIntent(openApp).setOngoing(true).setOnlyAlertOnce(true)
        .setCategory(Notification.CATEGORY_SERVICE).build()
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
        startForeground(105, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
      } else {
        startForeground(105, notification)
      }
      if (wakeLock == null) {
        wakeLock = getSystemService(PowerManager::class.java)
          .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "OpenWearables:ResearchCapture")
          .apply { setReferenceCounted(false); acquire() }
      }
      receiver?.send(0, null)
    } catch (error: Exception) {
      releaseWakeLock()
      receiver?.send(1, Bundle().apply { putString("error", error.message) })
      stopSelf()
    }
    return START_NOT_STICKY
  }

  private fun releaseWakeLock() {
    wakeLock?.let { if (it.isHeld) it.release() }
    wakeLock = null
  }

  override fun onDestroy() {
    releaseWakeLock()
    stopForeground(STOP_FOREGROUND_REMOVE)
    super.onDestroy()
  }
}
