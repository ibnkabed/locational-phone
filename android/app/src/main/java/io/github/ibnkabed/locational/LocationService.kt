package io.github.ibnkabed.locational

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.IBinder

/**
 * Keeps the app alive while a change is planned or active (the timers and the once-a-second feed run in the app),
 * with a notification that returns the real location in one tap. Closing the app from recents returns it too.
 */
class LocationService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        Engine.init(this)
        if (intent?.action == ACTION_RETURN) {
            Engine.returnNow()
            return START_NOT_STICKY
        }
        if (intent?.action == ACTION_STOP) {
            // Queued after the start that made this service: startForeground already ran, so stopping is safe.
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return START_NOT_STICKY
        }
        val nm = getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CHANNEL, "Location change", NotificationManager.IMPORTANCE_LOW))
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        val back = PendingIntent.getService(this, 1, Intent(this, LocationService::class.java).setAction(ACTION_RETURN),
            PendingIntent.FLAG_IMMUTABLE)
        val n = Notification.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.ic_menu_mylocation)
            .setContentTitle("Locational")
            .setContentText("Location change in progress")
            .setContentIntent(open)
            .setOngoing(true)
            .addAction(Notification.Action.Builder(null, "Return the real location", back).build())
            .build()
        try {
            startForeground(1, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION)
        } catch (_: Exception) {
            stopSelf() // no location permission yet: the change still works while the app is open
        }
        return START_NOT_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        Engine.resetBeforeExit()
        stopSelf()
    }

    companion object {
        private const val CHANNEL = "change"
        private const val ACTION_RETURN = "return"
        private const val ACTION_STOP = "stop"
        private var running = false

        fun start(context: Context) {
            if (context.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED) return
            try {
                context.startForegroundService(Intent(context, LocationService::class.java))
                running = true
            } catch (_: Exception) {}
        }

        /** Sent as a command, never stopService: a stop right after the start must not beat its startForeground. */
        fun stop(context: Context) {
            if (!running) return
            running = false
            try {
                context.startService(Intent(context, LocationService::class.java).setAction(ACTION_STOP))
            } catch (_: Exception) {
                context.stopService(Intent(context, LocationService::class.java))
            }
        }
    }
}
