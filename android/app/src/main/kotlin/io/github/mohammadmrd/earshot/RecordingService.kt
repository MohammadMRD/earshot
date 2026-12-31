package io.github.mohammadmrd.earshot

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.Uri
import android.os.IBinder
import android.os.PowerManager
import android.os.SystemClock
import androidx.compose.runtime.snapshotFlow
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import io.github.mohammadmrd.earshot.ui.Mode
import io.github.mohammadmrd.earshot.ui.clock
import io.github.mohammadmrd.earshot.ui.isolate
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

/** Keeps the app at work with the screen off or another app in front, and says so in a notification that can pause and end it. */
class RecordingService : Service() {
    private enum class Job { Recording, Pausing, Paused, Resuming, Finishing, Transcribing, Downloading }
    private data class Status(val job: Job, val what: String, val title: String, val percent: Int?, val since: Long?, val text: String? = null)

    private val scope = MainScope()
    private val model get() = (application as App).model
    private var last = 0
    /** The type Android has let this run with. */
    private var held = 0
    private val awake by lazy { getSystemService(PowerManager::class.java).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "earshot:work").apply { setReferenceCounted(false) } }

    private fun status(): Status? = with(model) {
        when {
            mode == Mode.Stopping -> Status(Job.Finishing, "run/$run", "Finishing the text", null, null)
            mode == Mode.Resuming -> Status(Job.Resuming, "run/$run", "Resuming", null, null, clock(pausedAt ?: 0.0))
            mode == Mode.Pausing -> Status(Job.Pausing, "run/$run", "Pausing", null, null, trouble)
            mode == Mode.Paused -> Status(Job.Paused, "run/$run", "Paused", null, null, trouble ?: clock(pausedAt ?: 0.0))
            recordingNow -> Status(Job.Recording, "run/$run", "Recording", null, startedAt)
            mode == Mode.File -> Status(Job.Transcribing, "run/$run", "Transcribing ${isolate(session?.name ?: "")}", (progress * 100).toInt(), null)
            else -> downloading?.let { (pack, i) -> Status(Job.Downloading, "pack/${pack.file}", "Downloading ${pack.name}", (100 * i.done / i.total).toInt(), null) }
        }
    }

    override fun onCreate() {
        super.onCreate()
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(CHANNEL, "Recording and transcription", NotificationManager.IMPORTANCE_LOW).apply { setShowBadge(false) },
        )
        scope.launch { snapshotFlow(::status).collect { update(it, started = false) } }
    }
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        last = startId
        intent?.data?.schemeSpecificPart?.let { when (intent.action) { STOP -> model.end(it); PAUSE -> model.pause(it); RESUME -> model.resume(it) } }
        update(status(), started = intent?.action == null)
        return START_NOT_STICKY
    }
    @SuppressLint("WakelockTimeout") // Recordings may last longer than any guess. onDestroy releases it.
    private fun update(now: Status?, started: Boolean) {
        // Also during a pause: going on from the notification needs the service that the open app has started.
        val recording = now != null && now.job <= Job.Finishing
        val type = if (recording) ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE else ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
        val shown = notification(now ?: Status(Job.Finishing, "", "Earshot", null, null))
        // Android wants every start answered in this way, even one that is over already. Anything more often would be
        // refused: in the background nobody may ask for the microphone again.
        if (started || now != null && type != held) try { ServiceCompat.startForeground(this, 1, shown, type); held = type; if (recording) model.guarded = true }
        catch (_: SecurityException) { return stopSelf() } // The microphone was forbidden meanwhile. onDestroy tells the app.
        catch (_: IllegalStateException) { return stopSelf() }
        else if (now != null) getSystemService(NotificationManager::class.java).notify(1, shown)
        if (now?.job == Job.Paused) { if (awake.isHeld) awake.release() } // All is written, and a pause may last all day.
        else if (now != null) awake.acquire()
        else if (last == 0 || stopSelfResult(last)) { if (awake.isHeld) awake.release(); ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE); held = 0 }
    }
    private fun notification(s: Status): Notification {
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        fun press(action: String) = PendingIntent.getService(this, 0, Intent(this, RecordingService::class.java).setAction(action).setData(Uri.fromParts("earshot", s.what, null)), PendingIntent.FLAG_IMMUTABLE) // Each job has its own, so that a late press cannot end the next one.
        return NotificationCompat.Builder(this, CHANNEL).setSmallIcon(R.drawable.ic_notification).setColor(0xffcf3a14.toInt()).setContentTitle(s.title)
            .setContentIntent(open).setOngoing(true).setOnlyAlertOnce(true).setSilent(true).setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .apply {
                if (s.since != null) setUsesChronometer(true).setShowWhen(true).setWhen(System.currentTimeMillis() - (SystemClock.elapsedRealtime() - s.since)) else setShowWhen(false)
                if (s.percent != null) setProgress(100, s.percent, false)
                if (s.text != null) setContentText(s.text).setStyle(NotificationCompat.BigTextStyle().bigText(s.text))
                if (s.job == Job.Recording && s.since != null) addAction(0, "Pause", press(PAUSE))
                if (s.job == Job.Pausing || s.job == Job.Paused) addAction(0, "Resume", press(RESUME))
                if (s.job != Job.Finishing) addAction(0, when (s.job) { Job.Recording -> "Stop"; Job.Pausing, Job.Paused, Job.Resuming -> "Finish"; else -> "Cancel" }, press(STOP))
            }.build()
    }
    /** Android lets a long transcription in the background go on for some hours only. In the open app it goes on. onDestroy tells the app. */
    override fun onTimeout(startId: Int, fgsType: Int) { stopSelf() }
    override fun onDestroy() { scope.cancel(); if (status() != null) model.unprotected(); if (awake.isHeld) awake.release(); super.onDestroy() }
    override fun onBind(intent: Intent?): IBinder? = null

    companion object {
        const val CHANNEL = "work"
        private const val STOP = "stop"
        private const val PAUSE = "pause"
        private const val RESUME = "resume"
        fun start(context: Context) {
            // Refused when the app is not in front. The work goes on while the app is open, and a recording ends when it is left.
            val service = Intent(context, RecordingService::class.java)
            try { ContextCompat.startForegroundService(context, service) } catch (_: IllegalStateException) {} catch (_: SecurityException) {}
        }
    }
}
