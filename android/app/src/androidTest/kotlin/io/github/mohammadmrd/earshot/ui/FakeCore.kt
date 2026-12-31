package io.github.mohammadmrd.earshot.ui

import android.net.Uri
import androidx.test.platform.app.InstrumentationRegistry
import io.github.mohammadmrd.earshot.core.Pack
import io.github.mohammadmrd.earshot.core.Problem
import io.github.mohammadmrd.earshot.core.Recording
import io.github.mohammadmrd.earshot.core.SpeechCore
import io.github.mohammadmrd.earshot.core.SpeechEvent
import io.github.mohammadmrd.earshot.core.SpeechException
import io.github.mohammadmrd.earshot.core.Word
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.UUID
import kotlin.math.abs
import kotlin.math.sin
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.receiveAsFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/** A scripted core for the interface: no microphone and no network. */
class FakeCore(private val root: File, private val persian: Boolean = false, installed: Boolean = true) : SpeechCore {
    @Volatile var fail: Problem? = null
    /** Seconds of sound the text never reaches. */
    @Volatile var missing = 0.0
    /** The time of one step of a download. */
    @Volatile var pace = 15L
    var cancelled = 0
    /** How long closing the microphone takes, and how often it was opened again. */
    @Volatile var closing = 50L
    @Volatile var reopened = 0
    /** How long going on takes. */
    @Volatile var slow = 150L
    /** The microphone is open. */
    @Volatile var listening = false
    /** The last words before a pause wait for this. */
    @Volatile var hold: Job? = null
    /** stop() fails, although the sound is on the disk. */
    @Volatile var stopFails = false
    /** The recording ends by itself after so many seconds. */
    @Volatile var limit = Double.MAX_VALUE
    /** What was really read for a transcription. */
    @Volatile var read: Uri? = null
    /** The recovery waits for this. */
    @Volatile var gate: Job? = null
    /** The folder of recordings cannot be listed. */
    @Volatile var blind = false
    private val active = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()

    override val packs = MutableStateFlow(list.map { it.copy(installed = installed && it.file in setOf("en-ru-uk.tzf", "fa.tzf")) })
    override fun suggestedPack() = "fa.tzf"
    override suspend fun install(file: String, progress: (Long, Long) -> Unit) {
        val total = packs.value.first { it.file == file }.bytes
        for (i in 1L..100) { delay(pace); if (i == 30L) fail?.let { throw SpeechException(it) }; progress(total * i / 100, total) }
        packs.value = packs.value.map { if (it.file == file) it.copy(installed = true) else it }
    }
    override suspend fun remove(file: String) { packs.value = packs.value.map { if (it.file == file) it.copy(installed = false) else it } }

    private val script = if (persian) listOf(
        "سلام، نسخهٔ جدید به دست تیم تست رسید؟", "بله، دیشب فرستادم. دو نفرشان جواب داده‌اند.", "عالی. دربارهٔ صفحهٔ جستجو چه گفتند؟",
        "سریع‌تر شده، ولی وقتی برمی‌گردی فیلترها پاک می‌شوند. امروز درستش می‌کنم.", "پس انتشار نسخهٔ Android را بگذاریم برای پنجشنبه.",
    ) else listOf(
        "The new build went out to the testers last night.", "Two of them have already written back.", "Search is faster, but the filters reset when you go back.",
        "I can fix that today, so let us move the release to Thursday.", "Please tell Sara before lunch.",
    )
    fun words(rounds: Int = 1): List<List<Word>> {
        var t = 0.4
        return List(rounds) { script }.flatten().map { line -> line.split(' ').map { w -> val d = 0.16 + 0.03 * w.length; Word(w, t, t + d).also { t += d + 0.05 } }.also { t += 0.5 } }
    }
    /** A quiet tone, on time with the words. */
    fun wav(to: File, seconds: Double) = to.apply {
        parentFile!!.mkdirs()
        val n = (seconds * 16000).toInt()
        val b = ByteBuffer.allocate(44 + n * 2).order(ByteOrder.LITTLE_ENDIAN)
        b.put("RIFF".toByteArray()).putInt(36 + n * 2).put("WAVEfmt ".toByteArray()).putInt(16).putShort(1).putShort(1).putInt(16000).putInt(32000).putShort(2).putShort(16).put("data".toByteArray()).putInt(n * 2)
        for (i in 0 until n) b.putShort((300 * sin(i * 0.05)).toInt().toShort())
        writeBytes(b.array())
    }

    override suspend fun record(lang: String): Recording {
        delay(150)
        fail?.let { throw SpeechException(it) }
        return object : Recording {
            override val id: UUID = UUID.randomUUID().also { active += it.toString() }
            private val channel = Channel<SpeechEvent>(Channel.UNLIMITED)
            override val events: Flow<SpeechEvent> = channel.receiveAsFlow()
            private var before = 0.0
            private var from = System.nanoTime()
            private val spoken get() = synchronized(this) { before + if (listening) (System.nanoTime() - from) / 1e9 else 0.0 }
            init { listening = true }
            private val said = ArrayList<Word>()
            private val job: Job = CoroutineScope(Dispatchers.Default).launch {
                channel.trySend(SpeechEvent.Started)
                channel.trySend(SpeechEvent.Language(if (persian) "fa" else "en", 0.95f))
                for (line in words(200)) {
                    var sent = 0
                    var beat = 0
                    var told = false
                    while (isActive) {
                        if (!listening) {
                            if (!told) { hold?.join(); line.filter { it.start < spoken }.drop(sent).let { if (it.isNotEmpty()) say(it); sent += it.size }; channel.trySend(SpeechEvent.Paused(spoken)); told = true }
                            delay(20); continue
                        }
                        told = false
                        val t = spoken
                        if (t > limit) { channel.close(); return@launch }
                        val heard = line.filter { it.start < t }
                        channel.trySend(SpeechEvent.Level(if (heard.isNotEmpty() && heard.last().end > t) (0.03 + 0.1 * abs(sin(t * 9)) * abs(sin(t * 2.3))).toFloat() else 0.0002f))
                        if (beat++ % 6 == 0) {
                            if (heard.size == line.size && t > line.last().end + 0.2) { say(line.drop(sent)); break }
                            if (heard.size - sent > 7) { say(heard.subList(sent, sent + 4)); sent += 4 }
                            val rest = heard.drop(sent)
                            if (rest.isNotEmpty()) channel.trySend(SpeechEvent.Partial(rest.dropLast(2), rest.takeLast(2)))
                        }
                        delay(33)
                    }
                }
            }
            private fun say(w: List<Word>) { said += w; channel.trySend(SpeechEvent.Commit(w)) }
            override suspend fun pause(): Double {
                delay(closing)
                synchronized(this) { before = spoken; listening = false }
                wav(File(root, "Recordings/$id/audio.wav"), before)
                return before
            }
            override suspend fun resume() {
                delay(slow)
                fail?.let { throw SpeechException(it) }
                if (!job.isActive) throw SpeechException(Problem.Engine, "The recording has ended.")
                synchronized(this) { from = System.nanoTime(); listening = true; reopened++ }
                channel.trySend(SpeechEvent.Started)
            }
            override suspend fun stop(): File {
                val end = spoken
                listening = false
                job.cancel(); job.join()
                delay(300)
                if (missing > 0) channel.trySend(SpeechEvent.Behind(missing))
                channel.close()
                val file = wav(File(root, "Recordings/$id/audio.wav"), end)
                active -= id.toString()
                if (stopFails) throw SpeechException(Problem.Engine, "The end could not be written.")
                return file
            }
            override fun cancel() { listening = false; active -= id.toString(); cancelled++; job.cancel(); channel.close() }
        }
    }
    override fun transcribe(source: Uri, lang: String): Flow<SpeechEvent> = flow {
        val from = InstrumentationRegistry.getInstrumentation().targetContext.contentResolver.openInputStream(source)
        if (from?.use { it.read(ByteArray(100)) } != 100) throw SpeechException(Problem.Decode)
        read = source
        emit(SpeechEvent.Language(if (persian) "fa" else "en", 0.95f))
        val all = words(2)
        all.forEachIndexed { i, line ->
            delay(pace * 10)
            if (i == 1) fail?.let { throw SpeechException(it) }
            emit(SpeechEvent.Commit(line)); emit(SpeechEvent.Progress((i + 1f) / all.size))
        }
    }
    override suspend fun unfinished(): List<File> = if (blind) emptyList() else { gate?.join(); sounds() }
    private fun sounds() = File(root, "Recordings").listFiles().orEmpty().filter { it.name !in active }.map { File(it, "audio.wav") }.filter { it.length() > 44 }

    private companion object {
        val list = listOf(
            Pack("en-ru-uk.tzf", "English, Russian, Ukrainian", listOf("en", "ru", "uk"), 33_400_935, false), Pack("en-es-it-pt.tzf", "Spanish, Italian, Portuguese", listOf("es", "it", "pt"), 32_201_841, false),
            Pack("uz.tzf", "Uzbek", listOf("uz-Latn", "uz-Cyrl"), 34_192_838, false), Pack("fa.tzf", "Persian", listOf("fa"), 35_815_690, false), Pack("ar.tzf", "Arabic (standard + 11 dialects)", listOf("ar", "ar-EG", "ar-IQ"), 31_288_180, false),
            Pack("fr-de.tzf", "French, German", listOf("fr", "de"), 32_274_593, false), Pack("hi-mr-ur.tzf", "Hindi, Marathi, Urdu", listOf("hi", "mr", "ur"), 31_845_582, false),
            Pack("bg-sr-hr-bs-sl-mk.tzf", "Bulgarian, Serbian, Croatian, Bosnian, Slovenian, Macedonian", listOf("bg", "sr", "sr_latn", "hr", "bs", "sl", "mk"), 36_792_910, false),
        )
    }
}
