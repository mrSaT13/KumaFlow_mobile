package com.kumaflow.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat

/**
 * Лёгкий foreground-service без собственной работы.
 *
 * Нужен, пока идёт синхронизация библиотеки/мозга или скачивание: Android
 * иначе может приостановить/убить процесс, и Dart-загрузки молча встанут.
 * Сами загрузки выполняет Flutter-изолятор; сервис только держит процесс
 * живым и показывает тихое уведомление в шторке.
 */
class DownloadKeepAliveService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        createChannel()
        val notification: Notification = NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("KumaFlow")
            .setContentText("Фоновая синхронизация и загрузка…")
            .setSmallIcon(R.drawable.ic_stat_sync)
            .setOngoing(true)
            .setSilent(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .build()
        startForeground(NOTIFICATION_ID, notification)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        return START_STICKY
    }

    override fun onDestroy() {
        try {
            stopForeground(true)
        } catch (_: Throwable) {
        }
        super.onDestroy()
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (nm.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "Фоновые задачи",
            NotificationManager.IMPORTANCE_LOW
        )
        channel.setShowBadge(false)
        nm.createNotificationChannel(channel)
    }

    companion object {
        private const val CHANNEL_ID = "kumaflow_keepalive"
        private const val NOTIFICATION_ID = 1000

        fun start(context: Context) {
            val intent = Intent(context, DownloadKeepAliveService::class.java)
            try {
                ContextCompat.startForegroundService(context, intent)
            } catch (_: Throwable) {
            }
        }

        fun stop(context: Context) {
            try {
                context.stopService(Intent(context, DownloadKeepAliveService::class.java))
            } catch (_: Throwable) {
            }
        }
    }
}
