package io.github.mohammadmrd.earshot.core

import android.content.Context
import android.net.Uri
import android.os.SystemClock
import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** Real recognition. Packs come from /data/local/tmp/earshot when they are there, else from the network. */
@RunWith(AndroidJUnit4::class)
class LiveCoreTest {
    private val tests: Context = InstrumentationRegistry.getInstrumentation().context
    private companion object {
        // The app also shares one pool between recordings and file imports.
        val context: Context get() = InstrumentationRegistry.getInstrumentation().targetContext
        val root by lazy { File(context.cacheDir, "core-test").apply { mkdirs() } }
        val core by lazy { LiveCore(context, root) }
    }

    @Before fun packs() = runBlocking {
        for (file in listOf("en-ru-uk.tzf", "fa.tzf")) {
            val near = File("/data/local/tmp/earshot", file)
            if (near.canRead() && !core.store.path(file).exists()) { core.store.folder.mkdirs(); near.copyTo(core.store.path(file)) }
            core.install(file) { _, _ -> }
        }
        for (key in listOf("language", "variant-en")) File(root, key).delete()
    }
    @After fun clean() { core.store.recordings.deleteRecursively() }

    private fun fixture(name: String): File = File(context.cacheDir, name).also { f -> tests.assets.open(name).use { i -> f.outputStream().use { i.copyTo(it) } } }
    /** Persian, a pause, then English starting just after 13 seconds. */
    private val clip: ShortArray by lazy {
        val b = java.nio.ByteBuffer.wrap(fixture("persian-english.wav").readBytes()).order(java.nio.ByteOrder.LITTLE_ENDIAN)
        ShortArray((b.capacity() - 44) / 2) { b.getShort(44 + it * 2) }
    }
    private fun text(events: List<SpeechEvent>): String {
        var words = listOf<Word>()
        for (e in events) when (e) {
            is SpeechEvent.Commit -> words = words + e.words
            is SpeechEvent.Replace -> words = e.words
            SpeechEvent.Reset -> words = emptyList()
            else -> {}
        }
        return words.joinToString(" ") { it.text }
    }
    private fun persian(s: String) = s.count { it in '\u0600'..'\u06ff' }
    private fun note(s: String) = Log.i("EarshotTest", s)

    /** Gives [x] in blocks; at real speed, or as fast as it is taken. */
    private class Fake(private val x: ShortArray, private val realtime: Boolean) : Sound {
        @Volatile var done = false
        @Volatile private var stopped = false
        private var thread: Thread? = null
        override fun start(to: Sound.Listener) {
            thread = Thread {
                val t0 = SystemClock.elapsedRealtime()
                for (i in x.indices step 512) {
                    if (stopped) break
                    if (realtime) (t0 + i / 16 - SystemClock.elapsedRealtime()).let { if (it > 0) Thread.sleep(it) }
                    val n = minOf(512, x.size - i)
                    to.sound(x.copyOfRange(i, i + n), n)
                }
                done = true
            }.apply { start() }
        }
        override fun stop() { stopped = true; thread?.join() }
    }
    private suspend fun Fake.await() { while (!done) delay(20) }

    private fun file(name: String, lang: String): List<SpeechEvent> = runBlocking {
        val t0 = SystemClock.elapsedRealtime()
        val events = core.transcribe(Uri.fromFile(fixture(name)), lang).toList()
        note("FILE $name $lang ${SystemClock.elapsedRealtime() - t0} ms: ${text(events)}")
        assertEquals(SpeechEvent.Progress(1f), events.last())
        events
    }
    @Test fun wavInPersian() { assertTrue(persian(text(file("persian-english.wav", "fa"))) > 20) }
    @Test fun wavInEnglish() {
        val s = text(file("persian-english.wav", "en"))
        assertTrue(s, s.count { it in 'a'..'z' } > 10)
    }
    @Test fun stereoM4a() { assertTrue(persian(text(file("stereo48.m4a", "fa"))) > 20) }
    @Test fun detectedLanguage() {
        val events = file("persian-english.wav", "auto")
        assertEquals("fa", events.filterIsInstance<SpeechEvent.Language>().last().lang)
        assertTrue(persian(text(events)) > 20)
    }
    @Test fun notAudio() = runBlocking {
        val f = File(context.cacheDir, "text.wav").apply { writeText("This is no sound at all.") }
        try { core.transcribe(Uri.fromFile(f), "en").toList(); fail("Accepted") } catch (e: SpeechException) { assertEquals(Problem.Decode, e.problem) }
        try { core.transcribe(Uri.fromFile(fixture("persian-english.wav")), "de").toList(); fail("No such pack") } catch (e: SpeechException) { assertEquals(Problem.NoPack, e.problem) }
    }

    @Test fun remoteUri() = runBlocking {
        for (scheme in listOf("https", "http", "android.resource")) {
            try {
                core.transcribe(Uri.parse("$scheme://invalid.invalid/example.wav"), "en").toList()
                fail("Accepted $scheme")
            } catch (e: SpeechException) {
                assertEquals(Problem.Decode, e.problem)
                assertEquals(null, e.cause)
            }
        }
    }

    @Test fun live() = runBlocking {
        val sound = Fake(clip, realtime = true)
        val t0 = SystemClock.elapsedRealtime()
        val rec = core.record("fa", sound)
        val began = SystemClock.elapsedRealtime() - t0
        val events = async(Dispatchers.Default) { rec.events.toList() }
        sound.await()
        val t1 = SystemClock.elapsedRealtime()
        val wav = rec.stop()
        val took = SystemClock.elapsedRealtime() - t1
        val all = withTimeout(5000) { events.await() }
        note("LIVE began $began ms, stop $took ms, worst lag ${all.filterIsInstance<SpeechEvent.Behind>().maxOfOrNull { it.seconds } ?: 0.0} s: ${text(all)}")
        assertEquals(SpeechEvent.Started, all.first { it !is SpeechEvent.Level })
        assertTrue(text(all), persian(text(all)) > 20)
        assertEquals(44L + clip.size * 2, wav.length())
        assertEquals(wav, rec.stop())
        assertEquals(listOf(wav), core.unfinished())
    }
    @Test fun liveSpeed() = runBlocking {
        val sound = Fake(clip, realtime = false)
        val rec = DiskRecording(core.pool, "fa", sound, patience = 120_000)
        val start = SystemClock.elapsedRealtime()
        rec.begin()
        sound.await()
        rec.stop()
        val ms = SystemClock.elapsedRealtime() - start
        val all = rec.events.toList()
        note("FAST $ms ms for ${clip.size} frames: ${text(all)}")
        assertTrue(persian(text(all)) > 20)
        assertEquals(0.0, all.filterIsInstance<SpeechEvent.Behind>().lastOrNull()?.seconds ?: 0.0, 0.0)
    }

    @Test fun liveDetection() {
        core.store.save("language", "en")
        val audio = ShortArray(20 * RATE) + clip.copyOf(9 * RATE)
        val samples = FloatArray(audio.size) { audio[it] / 32768f }
        fun decode(lang: String, from: Int): Pair<Int, List<SpeechEvent>> {
            val events = ArrayList<SpeechEvent>()
            val decoder = LiveDecoder(core.pool, lang, if (lang == "auto") 8 * RATE else 3600 * RATE) { events += it }
            try {
                for (i in from until samples.size step 4096) {
                    decoder.push(samples.copyOfRange(i, minOf(i + 4096, samples.size)))
                    if (lang == "auto" && i in 16 * RATE until 20 * RATE) assertTrue(decoder.offset >= 14 * RATE)
                }
                decoder.finish()
                return decoder.offset to events
            } finally { decoder.release() }
        }
        val (offset, all) = decode("auto", 0)
        assertEquals("fa", all.filterIsInstance<SpeechEvent.Language>().last().lang)
        assertEquals(1, all.count { it == SpeechEvent.Reset })
        assertTrue(offset in 15 * RATE..20 * RATE)
        val direct = decode("fa", offset).second
        note("AUTO from $offset: ${text(all)} / DIRECT ${text(direct)}")
        assertTrue(persian(text(all)) > 20)
        assertEquals(text(direct), text(all))
    }
    /** Sessions are renewed in long recordings: nothing lost or doubled, times go on. */
    @Test fun renewal() {
        // Only the English sentence. The English model guesses different words for Persian on each cut.
        val english = clip.copyOfRange(13 * RATE, clip.size)
        val x = FloatArray(english.size + 2 * RATE) { if (it < english.size) english[it] / 32768f else 0f }
        fun run(segment: Int): List<Word> {
            val events = ArrayList<SpeechEvent>()
            val d = LiveDecoder(core.pool, "en", segment) { events += it }
            try {
                repeat(3) { for (i in x.indices step 1600) d.push(x.copyOfRange(i, minOf(x.size, i + 1600))) }
                d.finish()
            } finally { d.release() }
            var words = listOf<Word>()
            for (e in events) { if (e is SpeechEvent.Commit) words = words + e.words; if (e is SpeechEvent.Replace) words = e.words }
            return words.filter { it.text.isNotBlank() }
        }
        val words = run(4 * RATE)
        note("RENEWED ${words.joinToString(" ") { it.text }}")
        assertTrue(words.zipWithNext().all { (a, b) -> a.start <= b.start })
        assertTrue(words.last().end > 2.0 * x.size / RATE)
        val whole = run(3600 * RATE)
        note("WHOLE ${whole.joinToString(" ") { it.text }}")
        fun plain(words: List<Word>) = words.map { w -> w.text.lowercase().filter { it.isLetterOrDigit() } }.filter { it.isNotEmpty() }
        repeat(3) { i ->
            val start = i * x.size.toDouble() / RATE
            val end = start + x.size.toDouble() / RATE
            val expected = plain(whole.filter { it.start >= start && it.start < end })
            assertTrue(expected.size >= 3)
            assertEquals(expected, plain(words.filter { it.start >= start && it.start < end }))
        }
    }
    @Test fun recoversFromErrors() = runBlocking {
        val failed = AtomicBoolean()
        val sound = Fake(clip, realtime = false)
        // This burst and its replay are all backlog at stop. Exercise recovery independently of the stop deadline.
        val rec = DiskRecording(core.pool, "fa", sound, patience = 120_000, read = { t, from, n ->
            if (from > 50_000 && failed.compareAndSet(false, true)) error("test")
            t.read(from, n)
        })
        rec.begin(); sound.await(); rec.stop()
        val all = rec.events.toList()
        note("RECOVERED ${text(all)}")
        assertTrue(failed.get() && SpeechEvent.Reset in all && persian(text(all)) > 20)
        assertEquals(0.0, all.filterIsInstance<SpeechEvent.Behind>().last().seconds, 0.0)

        val stuck = Fake(clip, realtime = false)
        val lost = DiskRecording(core.pool, "fa", stuck, read = { t, from, n -> if (from > 50_000) error("test") else t.read(from, n) })
        lost.begin(); stuck.await()
        assertEquals("Audio lost with the engine", 44L + clip.size * 2, lost.stop().length())
        assertTrue(lost.events.toList().filterIsInstance<SpeechEvent.Behind>().last().seconds > 5)
    }
    @Test fun impatientStop() = runBlocking {
        val sound = Fake(clip + clip + clip, realtime = false)
        val reading = CountDownLatch(1)
        val rec = DiskRecording(core.pool, "fa", sound, patience = 50, read = { track, from, n ->
            reading.countDown()
            Thread.sleep(200)
            track.read(from, n)
        })
        rec.begin(); sound.await()
        // Time catch-up independently of cold model loading.
        assertTrue(reading.await(60, TimeUnit.SECONDS))
        val t0 = SystemClock.elapsedRealtime()
        rec.stop()
        note("IMPATIENT ${SystemClock.elapsedRealtime() - t0} ms")
        assertTrue(SystemClock.elapsedRealtime() - t0 < 5000)
        assertTrue(rec.events.toList().filterIsInstance<SpeechEvent.Behind>().last().seconds > 0)
    }
    @Test fun interruptedFinish() = runBlocking {
        val sound = Fake(ShortArray(4096), realtime = false)
        val read = CountDownLatch(1)
        val finishing = AtomicBoolean()
        val rec = DiskRecording(core.pool, "fa", sound, patience = 500, finish = {
            finishing.set(true)
            Thread.sleep(800)
            it.finish()
        }, read = { track, from, n -> track.read(from, n).also { read.countDown() } })
        rec.begin(); sound.await()
        assertTrue(read.await(60, TimeUnit.SECONDS))
        rec.stop()
        assertTrue(finishing.get())
        assertTrue(rec.events.toList().filterIsInstance<SpeechEvent.Behind>().last().seconds > 0)
    }

    @Test fun failedFinalization() = runBlocking {
        for (failStop in listOf(false, true)) {
            val sound = object : Sound {
                override fun start(to: Sound.Listener) = to.sound(clip, RATE)
                override fun stop() { if (failStop) error("stop") }
            }
            val rec = DiskRecording(core.pool, "fa", sound)
            rec.begin()
            if (!failStop) rec.track.release() // The last header write will fail.
            try { rec.stop(); fail("Finalization succeeded") } catch (_: SpeechException) {}
            assertTrue(rec.track.file in core.unfinished())
            assertEquals(44L + RATE * 2, rec.track.file.length())
        }
    }

    private class Sink : Sound.Listener {
        var blocks = 0
        override fun sound(x: ShortArray, n: Int) { blocks++ }
        override fun gap() {}
        override fun warn(message: String) {}
    }

    @Test fun writerStopsBeforeReturn() {
        val sink = Sink()
        val reading = CountDownLatch(1)
        val mic = Mic {
            object : Mic.Input {
                override fun read(x: ShortArray): Int {
                    if (reading.count == 0L) return 0
                    reading.countDown()
                    Thread.sleep(1200)
                    return x.size
                }
                override fun release() {}
            }
        }
        mic.start(sink)
        try { assertTrue(reading.await(5, TimeUnit.SECONDS)) } finally { mic.stop() }
        assertEquals(1, sink.blocks)
    }

    @Test fun stalledMicReopens() {
        var opened = 0
        var ready = false
        val sink = object : Sound.Listener {
            val resumed = CountDownLatch(1)
            var padded = false
            override fun sound(x: ShortArray, n: Int) { resumed.countDown() }
            override fun gap() { if (resumed.count > 0) padded = ready }
            override fun warn(message: String) {}
        }
        val mic = Mic {
            if (++opened == 2) { Thread.sleep(200); ready = true }
            object : Mic.Input {
                override fun read(x: ShortArray) = if (ready) { x.fill(1); x.size } else 0 // Silence would be a reason to try again.
                override fun release() {}
            }
        }
        mic.start(sink)
        try { assertTrue(sink.resumed.await(8, TimeUnit.SECONDS)) } finally { mic.stop() }
        assertTrue(sink.padded)
        assertEquals(2, opened)
    }

    @Test fun cancelling() = runBlocking {
        val sound = Fake(clip, realtime = true)
        val rec = core.record("fa", sound)
        delay(500)
        rec.cancel()
        withTimeout(1000) { rec.events.toList() }
        try { rec.stop(); fail("Stopped a cancelled recording") } catch (_: SpeechException) {}
        assertEquals(0, core.store.recordings.list()!!.size)
        // A microphone that gives nothing, given up on before it has begun.
        val silent = object : Sound { @Volatile var open = false; override fun start(to: Sound.Listener) { open = true }; override fun stop() { open = false } }
        val job = CoroutineScope(Dispatchers.Default).launch { core.record("fa", silent) }
        while (!silent.open) delay(5)
        job.cancel(); job.join()
        withTimeout(3000) { while (silent.open || core.store.recordings.list()!!.isNotEmpty()) delay(10) }
    }
    /** The folder a killed process leaves behind. */
    @Test fun unfinished() = runBlocking {
        val dir = File(core.store.recordings, "left").apply { mkdirs() }
        File(dir, "open").createNewFile()
        Track(File(dir, "audio.wav")).apply { append(clip, clip.size); release() }
        val sound = Fake(clip, realtime = true)
        val running = core.record("fa", sound)
        val found = core.unfinished()
        running.cancel()
        assertEquals(listOf(File(dir, "audio.wav")), found)
        assertTrue(persian(text(core.transcribe(Uri.fromFile(found[0]), "fa").toList())) > 20)
    }
    /** Dictation into other apps leaves nothing behind, not even after a crash. */
    @Test fun dictationIsNotKept() = runBlocking {
        val sound = Fake(clip, realtime = false)
        val rec = core.record("fa", sound, keep = false)
        sound.await()
        assertTrue(core.unfinished().isEmpty())
        assertFalse(rec.stop().exists())
        assertTrue(persian(text(rec.events.toList())) > 20)
        val folder = File(root, "Dictation")
        assertTrue(folder.list().isNullOrEmpty())
        File(folder, "left").mkdirs()
        LiveCore(context, root)
        assertFalse(folder.exists())
    }
    /** The app, the keyboard and the floating button share one microphone. */
    @Test fun oneRecordingAtATime() {
        val to = object : Sound.Listener { override fun sound(x: ShortArray, n: Int) {}; override fun gap() {}; override fun warn(message: String) {} }
        fun mic() = Mic { object : Mic.Input { override fun read(x: ShortArray) = x.size.also { Thread.sleep(5) }; override fun release() {} } }
        val first = mic().apply { start(to) }
        val second = mic()
        try { second.start(to); fail("Two at once") } catch (e: SpeechException) { assertEquals(Problem.MicBusy, e.problem) }
        second.stop() // Must not free what it never had.
        try { mic().start(to); fail("Two at once") } catch (e: SpeechException) { assertEquals(Problem.MicBusy, e.problem) }
        first.stop()
        mic().apply { start(to); stop() }
    }
    @Test fun idleModels() = runBlocking {
        val pool = ModelPool(core.store, { n -> context.assets.open(n).use { it.readBytes() } }, CoroutineScope(Dispatchers.Default), idle = 500)
        val model = pool.model(core.store.entry("fa.tzf"))
        delay(1000)
        assertEquals("A model in use was dropped", 1, pool.loaded)
        model.release()
        withTimeout(3000) { while (pool.loaded > 0) delay(50) }
        assertFalse(model.shared)
    }
    /** The emulator's microphone, which only gives silence here: capture must begin and end cleanly. */
    @Test fun microphone() = runBlocking {
        val asked = context.checkSelfPermission(android.Manifest.permission.RECORD_AUDIO) == android.content.pm.PackageManager.PERMISSION_GRANTED
        if (!asked) try { core.record("fa"); fail("No permission needed?") } catch (e: SpeechException) { assertEquals(Problem.MicDenied, e.problem) }
        InstrumentationRegistry.getInstrumentation().uiAutomation.grantRuntimePermission(context.packageName, android.Manifest.permission.RECORD_AUDIO)
        val rec = core.record("fa")
        delay(1500)
        val t0 = SystemClock.elapsedRealtime()
        val seconds = (rec.stop().length() - 44) / 32000.0
        note("MIC $seconds s, stop ${SystemClock.elapsedRealtime() - t0} ms")
        assertTrue("$seconds s", seconds in 1.2..2.5)
    }
}
