package io.github.mohammadmrd.earshot.ui

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.res.AssetFileDescriptor
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.net.Uri
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.ContextCompat
import java.io.IOException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** Plays a transcript's audio. */
class Player(private val context: Context, private val scope: CoroutineScope, private val failed: () -> Unit) {
    var playing by mutableStateOf(false)
        private set
    /** Seconds from the start; below 0 while nothing has been played. */
    var time by mutableDoubleStateOf(-1.0)
        private set
    private var source: Uri? = null
    private var media: MediaPlayer? = null
    private var ready = false
    private var opening: Job? = null
    private var clock: Job? = null
    private val audio = context.getSystemService(AudioManager::class.java)
    private val speech = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build()
    private val focus = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN).setAudioAttributes(speech).setOnAudioFocusChangeListener { if (it < 0) pause() }.build()
    /** Headphones were pulled out. */
    private val noisy = object : BroadcastReceiver() { override fun onReceive(context: Context, intent: Intent) = pause() }

    fun open(uri: Uri?) {
        if (uri == source) return
        close(); source = uri
    }
    private fun close() { opening?.cancel(); opening = null; pause(); media?.release(); media = null; ready = false; time = -1.0 }
    fun toggle() = if (playing) pause() else play(null)
    @OptIn(ExperimentalCoroutinesApi::class)
    fun play(from: Double?) {
        val uri = source ?: return
        val m = media
        if (m != null) { if (ready) start(m, from); return }
        opening?.cancel()
        // The app that owns the file may take its time. Another press begins again.
        opening = scope.launch {
            val file = scope.async(Dispatchers.IO) { context.contentResolver.openAssetFileDescriptor(uri, "r") ?: throw IOException() }
            try {
                file.await().use { load(it, from) }
            } catch (e: CancellationException) { file.invokeOnCompletion { if (it == null) file.getCompleted().close() }; throw e
            } catch (_: Exception) { close(); failed() }
        }
    }
    private fun load(file: AssetFileDescriptor, from: Double?) {
        val m = MediaPlayer()
        media = m
        m.setAudioAttributes(speech)
        m.setOnPreparedListener { ready = true; start(it, from) }
        m.setOnCompletionListener { pause(); time = -1.0; it.seekTo(0) }
        m.setOnErrorListener { _, _, _ -> close(); failed(); true }
        m.setDataSource(file); m.prepareAsync()
    }
    private fun start(m: MediaPlayer, from: Double?) {
        if (audio.requestAudioFocus(focus) != AudioManager.AUDIOFOCUS_REQUEST_GRANTED) return
        if (from != null) { m.seekTo((from * 1000).toLong(), MediaPlayer.SEEK_CLOSEST); time = from }
        m.start()
        if (playing) return
        playing = true
        ContextCompat.registerReceiver(context, noisy, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY), ContextCompat.RECEIVER_NOT_EXPORTED)
        clock = scope.launch { while (true) { time = m.currentPosition / 1000.0; delay(66) } }
    }
    fun pause() {
        if (!playing) return
        playing = false
        clock?.cancel()
        context.unregisterReceiver(noisy)
        try { media?.pause() } catch (_: IllegalStateException) {}
        audio.abandonAudioFocusRequest(focus)
    }
}
