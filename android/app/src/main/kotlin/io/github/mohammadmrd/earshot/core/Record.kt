package io.github.mohammadmrd.earshot.core

import android.annotation.SuppressLint
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Build
import android.os.Process
import java.io.File
import java.io.IOException
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.Semaphore
import java.util.concurrent.TimeUnit
import kotlin.math.abs
import kotlin.math.sqrt
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExecutorCoroutineDispatcher
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.onEach
import kotlinx.coroutines.flow.receiveAsFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

private fun priority(value: Int) { try { Process.setThreadPriority(value) } catch (_: RuntimeException) {} }

/** A thread for the recognizer, on the phone's fast cores. */
internal fun decodingThread(): ExecutorCoroutineDispatcher = Executors.newSingleThreadExecutor { work ->
    Thread({ priority(Process.THREAD_PRIORITY_FOREGROUND); work.run() }, "earshot-decoder")
}.asCoroutineDispatcher()

/** Where a recording's sound comes from. The tests have their own. */
internal interface Sound {
    /** Calls [Listener] from one thread, until [stop] has returned. May start again after that. */
    fun start(to: Listener)
    fun stop()
    interface Listener {
        fun sound(x: ShortArray, n: Int)
        /** Nothing came for a while: silence up to now. */
        fun gap()
        fun warn(message: String)
    }
}

/** Capture writes to disk; recognition reads behind it at its own pace, and goes back in the file after an error. */
internal class DiskRecording(
    private val pool: ModelPool, private val lang: String, private val source: Sound,
    private val segment: Int = 15 * 60 * RATE,
    /** How long stop() lets recognition catch up. */
    private val patience: Long = 30_000,
    private val folder: File = pool.store.recordings,
    /** False: the audio only serves recognition, and goes with it. */
    private val keep: Boolean = true,
    private val finish: (LiveDecoder) -> Unit = LiveDecoder::finish,
    private val read: (Track, Int, Int) -> FloatArray = { track, from, n -> track.read(from, n) },
) : Recording, Sound.Listener {
    override val id: UUID = UUID.randomUUID()
    private val dir = File(folder, id.toString())
    /** There until the header of the finished file is right. */
    private val marker = File(dir, "open")
    val track: Track
    // Queue every transcript edit, but at most one unread meter and preview each.
    @Volatile private var levelPending = false
    @Volatile private var partialPending = false
    private val channel = Channel<SpeechEvent>(Channel.UNLIMITED)
    override val events: Flow<SpeechEvent> = channel.receiveAsFlow().onEach {
        if (it is SpeechEvent.Level) levelPending = false
        if (it is SpeechEvent.Partial) partialPending = false
    }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val thread = decodingThread()
    private var origin = 0L
    private var energy = 0.0
    private var faulty = false
    private var lag = 0.0
    /** No sound has come since the recording began or went on. */
    @Volatile private var fresh = true
    @Volatile private var paused = false
    /** Where the recording was paused, in frames. */
    private class Cut(val at: Int) { var told = false }
    @Volatile private var cuts = emptyList<Cut>()
    /** Recognition has given up. */
    private var gone = false
    /** Pausing, going on and ending: one after another. */
    private val turn = Mutex()
    private var committed = 0
    private var closed = false
    @Volatile private var cancelled = false
    /** How far recognition got. */
    private val reader: Deferred<Int>
    private val stopping: Deferred<File>

    init {
        LanguageChoice.check(pool.store, lang)
        synchronized(active) { active += id.toString() }
        try {
            if (!dir.mkdirs() || !marker.createNewFile()) throw IOException("Cannot create the recording.")
            track = Track(File(dir, "audio.wav"))
        } catch (e: Exception) { dir.deleteRecursively(); forget(); thread.close(); throw problem(e) }
        reader = scope.async(thread, CoroutineStart.LAZY) { try { decode() } finally { synchronized(this@DiskRecording) { gone = true; cuts.forEach { tell(it, false) } } } }
        stopping = scope.async(start = CoroutineStart.LAZY) { end() }
    }
    private fun forget() = synchronized(active) { active -= id.toString() }
    private fun emit(e: SpeechEvent) {
        when (e) {
            is SpeechEvent.Commit -> committed = e.words.lastOrNull()?.let { (it.end * RATE).toInt() } ?: committed
            is SpeechEvent.Replace -> committed = e.words.lastOrNull()?.let { (it.end * RATE).toInt() } ?: 0
            SpeechEvent.Reset -> committed = 0
            is SpeechEvent.Level -> if (levelPending) return else levelPending = true
            is SpeechEvent.Partial -> if (partialPending) return else partialPending = true
            else -> {}
        }
        channel.trySend(e)
    }

    /** Returns when sound arrives. Capture runs then, and models load while the first words go to disk. */
    suspend fun begin(wait: Long = 4000) {
        try {
            source.start(this)
            withTimeoutOrNull(wait) { while (fresh) delay(5) } ?: throw SpeechException(Problem.MicBusy, "No sound arrives from the microphone.")
            reader.start()
        } catch (e: Throwable) { cancel(); throw e }
    }
    @Synchronized private fun tell(cut: Cut, whole: Boolean) { if (!cut.told) { cut.told = true; emit(SpeechEvent.Paused(cut.at.toDouble() / RATE, whole)) } }
    override suspend fun pause(): Double = withContext(NonCancellable + Dispatchers.IO) { turn.withLock {
        if (!paused && !closed) try { source.stop() } finally { synchronized(this@DiskRecording) {
            paused = true
            faulty = false // Said again while it lasts.
            track.save()
            if (track.error != null) watch()
            val cut = Cut(track.cursor)
            cuts = cuts + cut
            if (gone || track.error != null) tell(cut, false) // The words up to there will not come, or not before there is space.
        } }
        track.cursor.toDouble() / RATE
    } }
    override suspend fun resume() = resume(4000)
    internal suspend fun resume(wait: Long) = withContext(NonCancellable + Dispatchers.IO) { turn.withLock {
        if (closed) throw SpeechException(Problem.Engine, "The recording has ended.")
        if (!paused) return@withLock
        synchronized(this@DiskRecording) { fresh = true; paused = false; faulty = false }
        try {
            source.start(this@DiskRecording)
            withTimeoutOrNull(wait) { while (fresh && !stopping.isActive) delay(5) }
            synchronized(this@DiskRecording) { paused = fresh } // From here on it is too late.
            if (paused) throw SpeechException(Problem.MicBusy, "No sound arrives from the microphone.")
        } catch (e: Throwable) {
            synchronized(this@DiskRecording) { paused = true }
            source.stop()
            throw problem(e)
        }
    } }
    private fun limit() {
        warn("Recording stopped at the WAV size limit.")
        stopping.start()
    }
    @Synchronized override fun sound(x: ShortArray, n: Int) {
        if (closed || paused || track.cursor == Track.LIMIT) return
        // The clock of recorded time: it stands still during a pause.
        if (fresh) origin = System.nanoTime() - (track.cursor.toLong() + n) * 1_000_000_000L / RATE
        track.append(x, minOf(n, Track.LIMIT - track.cursor))
        if (track.cursor == Track.LIMIT) limit()
        watch()
        if (fresh) { emit(SpeechEvent.Started); fresh = false }
        energy = 0.0
        for (i in 0 until n) energy += x[i].toDouble() * x[i]
        emit(SpeechEvent.Level((sqrt(energy / n) / 32768).toFloat()))
    }
    private fun watch() {
        val fault = track.error
        if ((fault != null) != faulty) {
            faulty = fault != null
            warn(when {
                fault == null -> "Recording again."
                (fault as? SpeechException)?.problem == Problem.DiskFull -> "The phone is full. Nothing more is recorded until there is space."
                else -> "The recording cannot be saved. ${fault.message}"
            })
        }
    }
    @Synchronized override fun gap() {
        if (fresh || closed || paused || track.cursor == Track.LIMIT) return
        val frames = (System.nanoTime() - origin) / 1_000_000 * (RATE / 1000)
        track.pad(minOf(frames, Track.LIMIT.toLong()).toInt())
        if (track.cursor == Track.LIMIT) limit()
    }
    override fun warn(message: String) = emit(SpeechEvent.Warning(message))
    private fun behind(seconds: Double) {
        val value = if (seconds > 1) seconds else 0.0
        if (abs(value - lag) >= 1 || (value == 0.0 && lag != 0.0)) { lag = value; emit(SpeechEvent.Behind(value)) }
    }

    private suspend fun decode(): Int {
        val job = currentCoroutineContext()
        var decoder: LiveDecoder? = null
        var frame = 0
        var passed = 0
        var failedAt = -1
        var tries = 0
        try {
            Native.pinToBigCores()
            while (true) {
                val ended = track.ended // Before the count: what was written until then is in it.
                val count = track.published
                val cut = cuts.firstOrNull { it.at > passed } // After the count: no sound beyond a pause is in it unnoticed.
                try {
                    job.ensureActive()
                    val d = decoder ?: LiveDecoder(pool, lang, segment, { job.ensureActive() }, ::emit).also { decoder = it }
                    job.ensureActive()
                    if (frame == cut?.at) {
                        d.settle(); passed = frame; behind(0.0)
                        tell(cut, true)
                    } else if (frame < count) {
                        val n = minOf(4096, count - frame, (cut?.at ?: count) - frame)
                        val before = d.offset
                        d.push(read(track, frame, n))
                        frame += n
                        if (d.offset != before) tries = 0
                        behind((count - frame).toDouble() / RATE)
                    } else if (ended) { finish(d); behind(0.0); return frame
                    } else delay(if (paused) 200 else 32)
                } catch (e: CancellationException) { throw e
                } catch (e: Exception) {
                    // An error at the same place again would only repeat.
                    val again = frame > failedAt && tries < 3
                    failedAt = frame; tries++
                    if (!again || try { decoder?.restart(); false } catch (_: Exception) { true }) {
                        behind(0.0)
                        warn("Transcription stopped. The recording goes on and its audio is safe.")
                        return minOf(committed, count - 1)
                    }
                    frame = decoder?.offset ?: 0
                    warn("Transcribing again from the saved audio.")
                }
            }
        } catch (_: LinkageError) {
            warn("The speech engine could not load. The audio is safe.")
            return -1
        } finally { decoder?.release() }
    }
    private suspend fun end(): File {
        try {
            turn.withLock { try { source.stop() } finally {
                synchronized(this) { closed = true; track.close() }
            } }
            track.error?.let { throw it }
            if (track.published == 0) throw SpeechException(Problem.MicBusy, "Nothing was recorded.")
            // Patience limits catch-up. A native call already in progress must return before we free its session.
            val reached = if (cancelled) null else withTimeoutOrNull(patience) { reader.await() }
            if (cancelled) throw SpeechException(Problem.Engine, "The recording was cancelled.")
            if (reached == null) reader.cancelAndJoin()
            if (reached == null || reached < track.cursor) {
                val missing = track.cursor - (reached ?: committed).coerceAtLeast(0)
                emit(SpeechEvent.Behind(maxOf(1, missing).toDouble() / RATE))
                warn("The text is incomplete. The audio is saved and can be transcribed again.")
            }
            if (!marker.delete() && marker.exists()) throw IOException("Cannot finalize the recording.")
            return track.file
        } catch (e: Throwable) {
            if (cancelled || !keep || track.published == 0 && track.file.length() <= Track.HEADER) dir.deleteRecursively()
            throw problem(e)
        } finally {
            channel.close()
            reader.cancelAndJoin()
            try { track.release() } catch (_: IOException) {}
            if (!keep) dir.deleteRecursively()
            forget()
            thread.close()
        }
    }
    override suspend fun stop(): File = stopping.await()
    override fun cancel() {
        if (stopping.isCompleted) return
        cancelled = true
        channel.close() // At once: nothing more is said about it.
        stopping.start()
    }
    companion object {
        /** Recordings being made. Any other with a marker was cut short, and its header may be wrong. */
        private val active = HashSet<String>()
        fun unfinished(store: Store): List<File> = (store.recordings.listFiles() ?: emptyArray()).mapNotNull { dir ->
            if (synchronized(active) { dir.name in active }) return@mapNotNull null
            val open = File(dir, "open")
            File(dir, "audio.wav").takeIf {
                if (open.exists()) try { Track.repair(it) && (open.delete() || true) } catch (_: IOException) { false } else it.length() > Track.HEADER
            }
        }
    }
}

/** The phone's microphone. Reopens it when the system takes it away. */
internal class Mic(private val open: (Int) -> Input? = ::openRecord) : Sound {
    internal interface Input {
        fun read(x: ShortArray): Int
        /** Android gives it silence, because of a call for example. Null: not known yet. */
        fun silenced(): Boolean? = false
        fun release()
    }
    /** One recording at a time in the app, the keyboard and the floating button together. */
    private companion object { val free = Semaphore(1) }
    @Volatile private var stopped = false
    private var thread: Thread? = null
    private var mine = false

    private fun acquire(source: Int) = try { open(source) } catch (_: RuntimeException) { null }
    private fun acquire() = acquire(MediaRecorder.AudioSource.VOICE_RECOGNITION) ?: acquire(MediaRecorder.AudioSource.MIC)
    private fun Input.close() { try { release() } catch (_: RuntimeException) {} }
    override fun start(to: Sound.Listener) {
        stopped = false
        // A moment of patience for the recording before, which may be closing.
        if (!free.tryAcquire(500, TimeUnit.MILLISECONDS)) throw SpeechException(Problem.MicBusy, "Earshot is already recording.")
        mine = true
        val first = acquire() ?: throw SpeechException(Problem.MicBusy)
        val again = thread != null
        thread = Thread({ priority(Process.THREAD_PRIORITY_AUDIO); run(first, to, again) }, "earshot-microphone")
        try { thread!!.start() } catch (e: Throwable) { first.close(); throw e }
    }
    /** [again]: after a pause. Silence during a call must not count as going on, or the microphone would hear by itself once the call ends. */
    private fun run(first: Input, to: Sound.Listener, again: Boolean) {
        var record: Input? = first
        val x = ShortArray(RATE / 32)
        var last = System.nanoTime()
        var zeros = 0
        var ever = false
        var retried = false
        var warned = false
        var sure = !again
        var held = ShortArray(0) // Until Android says whether it is real.
        try {
            while (!stopped) {
                val mic = record
                val n = try { mic?.read(x) ?: -1 } catch (_: RuntimeException) { -1 }
                if (n == 0 && System.nanoTime() - last < 3_000_000_000L) { Thread.sleep(10); continue }
                if (mic == null || n <= 0) {
                    if (mic != null) { mic.close(); record = null; held = ShortArray(0); to.warn("The microphone went away. Waiting for it.") }
                    if (!stopped) Thread.sleep(300)
                    if (!stopped) record = acquire()?.also { to.warn("Recording again.") }
                    to.gap()
                    last = System.nanoTime()
                    continue
                }
                last = System.nanoTime()
                if (sure) to.sound(x, n) else {
                    held += x.copyOf(n)
                    when (try { mic.silenced() } catch (_: RuntimeException) { null }) {
                        false -> { sure = true; to.sound(held, held.size) }
                        true -> held = ShortArray(0)
                        null -> {}
                    }
                    if (!sure) continue
                    held = ShortArray(0)
                }
                var quiet = true
                for (i in 0 until n) if (x[i] != 0.toShort()) { quiet = false; break }
                if (!quiet) { zeros = 0; ever = true; if (warned) { warned = false; to.warn("The microphone can be heard again.") }; continue }
                if (warned) continue
                zeros += n
                if (zeros < RATE) continue
                val muted = try { mic.silenced() == true } catch (_: RuntimeException) { false }
                if (muted) { warned = true; to.warn("Android has muted the microphone: another app is using it, or microphone access is off in the quick settings.") }
                // Some phones give nothing for speech recognition, but do for a plain recording.
                else if (!ever && !retried && zeros >= 2 * RATE) {
                    retried = true; mic.close(); record = acquire(MediaRecorder.AudioSource.MIC) ?: acquire(); to.gap()
                    last = System.nanoTime()
                } else if (zeros >= 5 * RATE) { warned = true; to.warn("No sound at all from the microphone. Check that it is not muted.") }
            }
            // Drain at most the four seconds the recorder buffers.
            if (sure) record?.let {
                repeat(4 * RATE / x.size) { _ ->
                    val n = it.read(x)
                    if (n <= 0) return@let
                    to.sound(x, n)
                    if (n < x.size) return@let
                }
            }
            // A stall shorter than the reopen timeout also belongs on the recording timeline.
            to.gap()
        } catch (_: Exception) {
            to.warn("The microphone stopped. The recorded audio is safe.")
        } finally { record?.close() }
    }
    override fun stop() {
        stopped = true
        thread?.join()
        if (mine) { mine = false; free.release() }
    }
}

@SuppressLint("MissingPermission")
private fun openRecord(source: Int): Mic.Input? {
    val need = AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
    val record = AudioRecord(source, RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, maxOf(need, 4 * RATE * 2))
    try {
        if (record.state == AudioRecord.STATE_INITIALIZED) {
            record.startRecording()
            if (record.recordingState == AudioRecord.RECORDSTATE_RECORDING) return object : Mic.Input {
                override fun read(x: ShortArray) = record.read(x, 0, x.size, AudioRecord.READ_NON_BLOCKING)
                override fun silenced() = if (Build.VERSION.SDK_INT < 29) false else record.activeRecordingConfiguration?.isClientSilenced
                override fun release() = record.release()
            }
        }
    } catch (_: RuntimeException) {}
    record.release()
    return null
}
