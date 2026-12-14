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
 *
 * Важно про крэш 14.12.2026:
 * `ForegroundServiceDidNotStartInTimeException` — система даёт 5 секунд от
 * `startForegroundService()` до `startForeground()`. Если главный поток в это
 * время занят (у нас он мог быть занят сохранением 35k рейтингов), сервис не
 * успевал и приложение падало. Поэтому:
 *   1) канал уведомлений создаётся заранее (Application), а не в onCreate;
 *   2) `startForeground` — первая же строка onCreate, без лишней работы;
 *   3) START_NOT_STICKY: система не перезапускает сервис вслепую;
 *   4) ошибки старта глушим и останавливаем себя, а не роняем процесс.
 */
class DownloadKeepAliveService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        // Канал должен существовать до startForeground на Android 8+,
        // поэтому создаём его здесь без обращения к менеджеру, если уже есть.
        try {
            ensureChannel(this)
        } catch (_: Throwable) {
        }
        val notification: Notification = NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("KumaFlow")
            .setContentText("Фоновая синхронизация и загрузка…")
            .setSmallIcon(R.drawable.ic_stat_sync)
            .setOngoing(true)
            .setSilent(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .build()
        try {
            startForeground(NOTIFICATION_ID, notification)
        } catch (_: Throwable) {
            // Разрешение/тип сервиса не дали стартовать — лучше тихо
            // остановиться, чем уронить приложение.
            try {
                stopSelf()
            } catch (_: Throwable) {
            }
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        try {
            stopForeground(true)
        } catch (_: Throwable) {
        }
        super.onDestroy()
    }

    companion object {
        private const val CHANNEL_ID = "kumaflow_keepalive"
        private const val NOTIFICATION_ID = 1000

        /** Идемпотентность: не плодим startForegroundService на каждый вызов. */
        @Volatile
        private var started = false

        fun ensureChannel(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE)
                    as NotificationManager
            if (nm.getNotificationChannel(CHANNEL_ID) != null) return
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Фоновые задачи",
                NotificationManager.IMPORTANCE_LOW
            )
            channel.setShowBadge(false)
            nm.createNotificationChannel(channel)
        }

        fun start(context: Context) {
            if (started) return
            started = true
            val intent = Intent(context, DownloadKeepAliveService::class.java)
            try {
                ContextCompat.startForegroundService(context, intent)
            } catch (_: Throwable) {
                started = false
            }
        }

        fun stop(context: Context) {
            started = false
            try {
                context.stopService(
                    Intent(context, DownloadKeepAliveService::class.java)
                )
            } catch (_: Throwable) {
            }
        }
    }
}
