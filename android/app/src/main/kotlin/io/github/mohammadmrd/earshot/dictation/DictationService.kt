package io.github.mohammadmrd.earshot.dictation

import android.app.*
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import io.github.mohammadmrd.earshot.R
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.withTimeoutOrNull

/** A floating key is not an activity. Wait for Android to grant foreground capture before opening audio. */
class DictationService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, id: Int): Int {
        if (intent?.action == "stop") {
            owner?.finish()
            if (owner == null) stopSelf()
            return START_NOT_STICKY
        }
        val channel = "dictation"
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(channel, "Dictation", NotificationManager.IMPORTANCE_LOW))
        val stop = PendingIntent.getService(this, 0, Intent(this, javaClass).setAction("stop"), PendingIntent.FLAG_IMMUTABLE)
        val note = NotificationCompat.Builder(this, channel).setSmallIcon(R.drawable.ic_notification)
            .setContentTitle("Dictating with Earshot").setOngoing(true).setSilent(true)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .addAction(0, "Stop", stop).build()
        try {
            ServiceCompat.startForeground(this, 2, note, ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
            service = this
            if (owner == null) stopSelf() else ready.complete(true)
        } catch (_: RuntimeException) {
            ready.complete(false)
            stopSelf()
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        if (service === this) {
            service = null
            owner?.interrupt()
        }
        super.onDestroy()
    }

    internal companion object {
        private var owner: Dictation? = null
        private var service: DictationService? = null
        private var ready = CompletableDeferred<Boolean>()

        suspend fun enter(context: Context, key: Dictation): Boolean {
            if (owner != null) return false
            owner = key
            ready = CompletableDeferred()
            try { ContextCompat.startForegroundService(context, Intent(context, DictationService::class.java)) }
            catch (_: RuntimeException) { return false }
            return withTimeoutOrNull(4500) { ready.await() } == true
        }

        fun leave(key: Dictation) {
            if (owner !== key) return
            owner = null
            service?.stopSelf()
            service = null
        }
    }
}
