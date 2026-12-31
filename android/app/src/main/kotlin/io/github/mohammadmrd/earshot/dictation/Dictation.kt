package io.github.mohammadmrd.earshot.dictation

import android.Manifest
import android.app.KeyguardManager
import android.content.*
import android.content.pm.PackageManager
import android.os.PersistableBundle
import android.os.PowerManager
import android.os.SystemClock
import android.text.InputType.*
import android.widget.Toast
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.*
import androidx.core.content.ContextCompat
import io.github.mohammadmrd.earshot.App
import io.github.mohammadmrd.earshot.core.*
import io.github.mohammadmrd.earshot.ui.Face
import io.github.mohammadmrd.earshot.ui.StringMotion
import io.github.mohammadmrd.earshot.ui.plain
import kotlinx.coroutines.*

internal val Context.model get() = (applicationContext as App).model
internal val Context.options get() = getSharedPreferences("dictation", Context.MODE_PRIVATE)
internal fun Context.allowed() = checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
internal fun Context.unlocked() = getSystemService(PowerManager::class.java).isInteractive &&
    !getSystemService(KeyguardManager::class.java).isKeyguardLocked
internal fun String.atCursor(next: Char?): String =
    if (next != null && (next.isWhitespace() || next in ".,;:!?…،؛؟。！？、)]}»”’")) this else "$this "

// Survives switching keyboards and screen lock. Only notices, never dictated words.
internal object Feedback {
    var message by mutableStateOf<String?>(null)
}

@Composable
internal fun NoticeText(text: String, modifier: Modifier = Modifier) {
    LaunchedEffect(text) {
        delay(5500)
        if (Feedback.message == text) Feedback.message = null
    }
    androidx.compose.material3.Text(text, modifier.semantics { liveRegion = LiveRegionMode.Polite },
        style = io.github.mohammadmrd.earshot.ui.type(14, 500))
}
internal fun Context.settings() {
    startActivity(Intent(this, DictationSettings::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
}

internal fun privateField(type: Int) = when (type and TYPE_MASK_CLASS) {
    TYPE_CLASS_TEXT -> type and TYPE_MASK_VARIATION in setOf(
        TYPE_TEXT_VARIATION_PASSWORD, TYPE_TEXT_VARIATION_VISIBLE_PASSWORD, TYPE_TEXT_VARIATION_WEB_PASSWORD)
    TYPE_CLASS_NUMBER -> type and TYPE_MASK_VARIATION == TYPE_NUMBER_VARIATION_PASSWORD
    TYPE_NULL -> true
    else -> false
}

internal fun clip(text: String) = ClipData.newPlainText("Earshot", text).apply {
    description.extras = PersistableBundle().apply {
        putBoolean("android.content.extra.IS_SENSITIVE", true)
    }
}

/** Main thread. The destination is captured once, even if the keyboard moves while stop drains events. */
internal class Dictation(private val context: Context) {
    val motion = StringMotion()
    var face by mutableStateOf(Face.Record)
        private set
    var preview by mutableStateOf("")
        private set
    val active get() = face != Face.Record
    private var task: Job? = null
    private var released = CompletableDeferred<Unit>()
    private var copyOnly = false
    private var live: LiveText? = null
    /** Some apps restart their field when its text changes. It is the same one if our words are right there. */
    fun follows() = active && !copyOnly && live?.here() == true

    fun tell(text: String) {
        Feedback.message = text
        Toast.makeText(context.applicationContext, text, Toast.LENGTH_LONG).show()
    }

    fun finish() {
        if (!active || released.isCompleted) return
        face = Face.Finishing
        motion.mode = StringMotion.Mode.Busy
        released.complete(Unit)
    }

    fun interrupt() {
        copyOnly = true
        finish()
    }

    fun cancel() { task?.cancel() }

    private fun copy(text: String) = runCatching { context.getSystemService(ClipboardManager::class.java).setPrimaryClip(clip(text)) }.isSuccess
    /** When nothing comes of a dictation. Returns what there is to say about the text it had replaced. */
    private suspend fun takeBack(live: LiveText): String? {
        fun open() = !copyOnly && context.unlocked()
        val undone = open() && runCatching { live.undo() }.getOrDefault(false)
        if (live.replaced.isEmpty()) return null
        if (undone) {
            delay(150)
            if (open() && runCatching { live.restored() }.getOrDefault(false)) return null
        }
        return if (copy(live.replaced)) "Your selected text was copied." else "Your selected text could not be put back."
    }

    fun begin(multiline: Boolean, floating: Boolean = false, spot: Spot) {
        if (active || !context.unlocked()) return
        Feedback.message = null
        val app = context.model
        if (!context.allowed() || !app.ready) return context.settings()
        if (app.pausedAt != null) return tell("A recording is paused. Finish it in Earshot first.")
        if (app.recordingNow) return tell("Microphone in use. Stop recording in Earshot first.")
        val paragraphs = multiline && context.options.getBoolean("paragraphs", false)
        val lang = app.lang
        val live = LiveText(spot, SystemClock::uptimeMillis) { words ->
            plain(words).let { if (paragraphs) it else it.replace(Regex("\\R+"), " ") }
        }
        this.live = live
        live.begin()
        released = CompletableDeferred()
        copyOnly = false
        app.dictations++
        face = Face.Starting
        motion.mode = StringMotion.Mode.Busy
        val off = object : BroadcastReceiver() {
            override fun onReceive(c: Context, intent: Intent) = interrupt()
        }
        ContextCompat.registerReceiver(context.applicationContext, off, IntentFilter(Intent.ACTION_SCREEN_OFF), ContextCompat.RECEIVER_NOT_EXPORTED)
        task = CoroutineScope(Dispatchers.Main.immediate).launch {
            var recording: Recording? = null
            /** Always before anything else: an app may take long to answer about its text. */
            fun close() { recording?.cancel(); recording = null }
            val words = mutableListOf<Word>()
            var guess = emptyList<Word>()
            var missing = false
            var warning = false
            var needsPack = false
            try {
                if (floating && !DictationService.enter(context, this@Dictation)) {
                    tell("Android blocked microphone access. Try the Earshot keyboard.")
                    return@launch
                }
                if (released.isCompleted || !context.unlocked()) return@launch
                val r = app.core.dictate(lang)
                recording = r
                val events = launch {
                    r.events.collect { event ->
                        when (event) {
                            SpeechEvent.Started -> if (!released.isCompleted) {
                                face = Face.Stop
                                motion.mode = StringMotion.Mode.Live
                            }
                            is SpeechEvent.Level -> motion.level(event.rms)
                            is SpeechEvent.Partial -> {
                                guess = event.open + event.tail
                                preview = plain(words.takeLast(16) + guess)
                            }
                            is SpeechEvent.Commit, is SpeechEvent.Replace, SpeechEvent.Reset -> {
                                guess = emptyList()
                                if (event !is SpeechEvent.Commit) words.clear()
                                if (event is SpeechEvent.Commit) words += event.words
                                if (event is SpeechEvent.Replace) words += event.words
                                preview = plain(words.takeLast(16))
                            }
                            is SpeechEvent.Behind -> missing = event.seconds > 0
                            is SpeechEvent.Warning, is SpeechEvent.MissingPack -> {
                                warning = true
                                needsPack = needsPack || event is SpeechEvent.MissingPack
                                if (!released.isCompleted) {
                                    tell(if (event is SpeechEvent.MissingPack) "Download the language in Earshot."
                                        else "Check the microphone and available storage. Dictation stopped.")
                                    finish()
                                }
                            }
                            else -> Unit
                        }
                    }
                    finish()
                }
                val typing = launch {
                    while (true) {
                        delay(250)
                        if (!copyOnly && context.unlocked()) runCatching { live.show(words + guess) }
                    }
                }
                withTimeoutOrNull(600_000) { released.await() } ?: finish()
                typing.cancelAndJoin()
                try { r.stop() } catch (e: CancellationException) { throw e }
                catch (_: Exception) { warning = true; r.cancel() }
                events.join()
                recording = null
                // After an error the last guess is all there is of the end.
                val all = if (missing || warning) words + guess else words.toList()
                val text = live.format(all)
                val open = !copyOnly && context.unlocked()
                if (text.isBlank()) {
                    val result = if (warning) "Could not transcribe speech." else "No speech recognized."
                    tell(listOfNotNull(result, withContext(NonCancellable) { takeBack(live) }).joinToString(" "))
                } else {
                    val shown = open && runCatching { live.show(all, final = true) }.getOrDefault(false)
                    val placed = if (live.readable) {
                        if (shown) delay(150)
                        shown && !copyOnly && runCatching { live.settled() }.getOrDefault(false)
                    } else open && runCatching { spot.insert(text) }.getOrDefault(false)
                    if (placed) spot.done()
                    val notice = when {
                        placed -> ""
                        copy(text) ->
                            if (live.active) "Dictation stopped. The whole text is also copied." else "Text copied. Paste it where you want it."
                        else -> "Could not insert or copy text."
                    }
                    val message = if (missing || warning) "Text may be incomplete. $notice" else notice
                    if (message.isNotEmpty()) tell(message)
                }
                if (needsPack && !copyOnly && context.unlocked()) context.settings()
            } catch (e: CancellationException) {
                close()
                withContext(NonCancellable) { takeBack(live)?.let(::tell) }
                throw e
            } catch (e: Exception) {
                close()
                when ((e as? SpeechException)?.problem) {
                    Problem.MicDenied, Problem.NoPack -> if (!copyOnly) context.settings()
                    Problem.MicBusy -> tell("Microphone in use. Stop the other recording and try again.")
                    else -> tell("Could not start dictation. Check microphone access in Earshot.")
                }
            } finally {
                close()
                if (floating) DictationService.leave(this@Dictation)
                context.applicationContext.unregisterReceiver(off)
                preview = ""
                motion.level(0f)
                motion.mode = StringMotion.Mode.Idle
                app.dictations--
                face = Face.Record
                task = null
                this@Dictation.live = null
            }
        }
    }
}
