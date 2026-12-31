package io.github.mohammadmrd.earshot.core

import android.content.Context
import android.net.Uri
import android.os.SystemClock
import android.util.Log
import io.github.mohammadmrd.earshot.App
import io.github.mohammadmrd.earshot.ui.AppModel
import io.github.mohammadmrd.earshot.ui.Mode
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
import kotlinx.coroutines.flow.first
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
    /** A new take after every pause, as fast as it is taken. */
    private class Takes(private val takes: List<ShortArray>) : Sound {
        @Volatile var done = false
        @Volatile var open = false
        var next = 0
        var fail = false
        var silent = false
        lateinit var to: Sound.Listener
        private var thread: Thread? = null
        override fun start(to: Sound.Listener) {
            this.to = to; done = false; open = true
            if (fail) error("test")
            if (!silent) thread = Thread { val x = takes[next++]; for (i in x.indices step 512) minOf(512, x.size - i).let { n -> to.sound(x.copyOfRange(i, i + n), n) }; done = true }.apply { start() }
        }
        override fun stop() { thread?.join(); open = false }
        suspend fun await() { while (!done) delay(5) }
    }
    private fun words(events: List<SpeechEvent>): List<Word> {
        var words = listOf<Word>()
        for (e in events) { if (e is SpeechEvent.Commit) words = words + e.words; if (e is SpeechEvent.Replace) words = e.words; if (e == SpeechEvent.Reset) words = emptyList() }
        return words.filter { it.text.isNotBlank() }
    }
    private fun samples(wav: File) = java.nio.ByteBuffer.wrap(wav.readBytes()).order(java.nio.ByteOrder.LITTLE_ENDIAN).let { b -> ShortArray((b.capacity() - 44) / 2) { b.getShort(44 + it * 2) } }
    /** One file and one clock across several pauses, and every take has the words it has alone. */
    @Test fun pausesAreExact() = runBlocking {
        val english = clip.copyOfRange(13 * RATE, clip.size)
        // The second pause comes in the middle of the sentence.
        val takes = listOf(english + ShortArray(777), english.copyOf(english.size / 2 + 13), ShortArray(5001), english)
        val sound = Takes(takes)
        val rec = DiskRecording(core.pool, "en", sound, patience = 120_000)
        rec.begin()
        var frames = 0
        val cuts = ArrayList<Double>()
        for (i in takes.indices) {
            if (i > 0) rec.resume()
            sound.await()
            frames += takes[i].size
            if (i == takes.lastIndex) break
            cuts += rec.pause()
            assertEquals(frames.toDouble() / RATE, cuts.last(), 0.0)
            assertFalse(sound.open)
            // Whatever still comes from the old capture is not heard.
            sound.to.sound(ShortArray(512) { 9999 }, 512); sound.to.gap(); delay(300); sound.to.gap()
            assertEquals(cuts.last(), rec.pause(), 0.0) // Twice changes nothing.
            // A crash or power loss now: a right header, and all the sound.
            assertEquals(Track.header(frames).getInt(40), java.nio.ByteBuffer.wrap(rec.track.file.readBytes()).order(java.nio.ByteOrder.LITTLE_ENDIAN).getInt(40))
        }
        val wav = rec.stop()
        org.junit.Assert.assertArrayEquals(takes.reduce { a, b -> a + b }, samples(wav))
        val all = rec.events.toList()
        assertEquals(cuts, all.filterIsInstance<SpeechEvent.Paused>().map { it.at })
        assertEquals(takes.size, all.count { it == SpeechEvent.Started })
        assertEquals(0.0, all.filterIsInstance<SpeechEvent.Behind>().lastOrNull()?.seconds ?: 0.0, 0.0)
        val heard = words(all)
        note("PAUSED ${heard.joinToString(" ") { it.text }}")
        var start = 0
        takes.forEachIndexed { i, x ->
            val events = ArrayList<SpeechEvent>()
            LiveDecoder(core.pool, "en") { events += it }.apply { try { for (k in x.indices step 4096) push(FloatArray(minOf(4096, x.size - k)) { x[k + it] / 32768f }); finish() } finally { release() } }
            val from = start.toDouble() / RATE; val to = (start + x.size).toDouble() / RATE
            val alone = words(events)
            if (x.size > RATE) assertTrue(alone.isNotEmpty())
            val here = heard.filter { it.start >= from && it.start < to }
            assertEquals("Take $i", alone.map { it.text }, here.map { it.text })
            alone.zip(here).forEach { (a, b) -> assertEquals(a.start + from, b.start, 1e-6); assertEquals(a.end + from, b.end, 1e-6) }
            // The words before a pause are all there before it is announced.
            if (i < cuts.size) assertEquals(heard.filter { it.start < to }.map { it.text }, words(all.subList(0, all.indexOf(SpeechEvent.Paused(cuts[i])))).map { it.text })
            start += x.size
        }
    }
    /** Nobody waits for words that do not come. */
    @Test fun pauseWithoutAnEngine() = runBlocking {
        for (before in listOf(true, false)) {
            val sound = Takes(listOf(ShortArray(RATE), ShortArray(RATE)))
            val broken = AtomicBoolean(before)
            val rec = DiskRecording(core.pool, "en", sound, read = { t, from, n -> while (!broken.get()) Thread.sleep(5); error("test") })
            rec.begin(); sound.await()
            if (before) delay(3000) // It has given up.
            val at = rec.pause(); broken.set(true)
            val all = async(Dispatchers.Default) { rec.events.toList() }
            delay(3000)
            assertEquals(44L + RATE * 2, rec.stop().length())
            assertEquals(listOf(SpeechEvent.Paused(at, whole = false)), all.await().filterIsInstance<SpeechEvent.Paused>())
        }
    }
    /** Resume comes before the words are written, the engine gives up meanwhile, and no sound comes: the pause is told all the same, once. */
    @Test fun pauseIsToldWhateverHappensNext() = runBlocking<Unit> {
        val sound = Takes(listOf(ShortArray(RATE)))
        val broken = AtomicBoolean()
        val rec = DiskRecording(core.pool, "en", sound, read = { _, _, _ -> while (!broken.get()) Thread.sleep(5); error("test") })
        rec.begin(); sound.await()
        val at = rec.pause()
        sound.silent = true
        val going = async(Dispatchers.Default) { try { rec.resume(4000); fail("Resumed") } catch (_: SpeechException) {} }
        while (!sound.open) delay(5)
        broken.set(true); going.await()
        assertEquals(SpeechEvent.Paused(at, whole = false), withTimeout(5000) { rec.events.first { it is SpeechEvent.Paused } })
        rec.stop()
    }
    @Test fun failedResumeCanBeTriedAgain() = runBlocking {
        val sound = Takes(listOf(clip.copyOf(RATE), clip.copyOf(RATE + 5)))
        val rec = DiskRecording(core.pool, "fa", sound)
        rec.begin(); sound.await()
        assertEquals(1.0, rec.pause(), 0.0)
        sound.fail = true
        try { rec.resume(); fail("Resumed") } catch (_: SpeechException) {}
        sound.fail = false; sound.silent = true
        try { rec.resume(200); fail("Resumed in silence") } catch (e: SpeechException) { assertEquals(Problem.MicBusy, e.problem) }
        assertFalse(sound.open)
        sound.to.sound(clip, 512)
        assertEquals(1.0, rec.pause(), 0.0)
        sound.silent = false
        rec.resume(); sound.await()
        assertEquals(44L + (2 * RATE + 5) * 2, rec.stop().length())
        try { rec.resume(); fail("Resumed after the end") } catch (_: SpeechException) {}
    }
    @Test fun finishDuringPauseAndResume() = runBlocking {
        for (end in listOf(true, false)) repeat(5) { i ->
            val sound = Takes(listOf(ShortArray(RATE) { 1 }, ShortArray(RATE) { 2 }))
            val rec = DiskRecording(core.pool, "en", sound)
            rec.begin(); sound.await()
            val presses = listOf(
                async(Dispatchers.Default) { rec.pause() },
                async(Dispatchers.Default) { delay(i * 2L); try { rec.resume() } catch (_: SpeechException) {} },
                async(Dispatchers.Default) { delay(i * 3L); if (end) rec.stop() else rec.cancel() },
            )
            withTimeout(40_000) { presses.forEach { it.await() } }
            if (end) samples(rec.stop()).let { x -> assertTrue(x.size == RATE || x.size == 2 * RATE); assertTrue(x.take(RATE).all { it == 1.toShort() }) }
            else withTimeout(5000) { try { rec.stop(); fail("Stopped a cancelled recording") } catch (_: SpeechException) {} }
            assertFalse(sound.open)
        }
        // A silent microphone must not hold up Finish.
        val sound = Takes(listOf(ShortArray(RATE) { 1 }))
        val rec = DiskRecording(core.pool, "en", sound)
        rec.begin(); sound.await(); rec.pause(); sound.silent = true
        val going = async(Dispatchers.Default) { try { rec.resume(60_000); fail("Resumed") } catch (_: SpeechException) {} }
        while (!sound.open) delay(5)
        assertEquals(44L + RATE * 2, withTimeout(20_000) { rec.stop() }.length())
        going.await()
    }
    /** Pausing gives the microphone back, and the next capture is a new one. */
    @Test fun pauseReleasesTheMicrophone() = runBlocking {
        var opened = 0; var released = 0; val reads = java.util.concurrent.atomic.AtomicInteger()
        fun mic() = Mic { opened++; object : Mic.Input { override fun read(x: ShortArray): Int { Thread.sleep(30); reads.incrementAndGet(); x.fill(5); return x.size }; override fun release() { released++ } } }
        val rec = DiskRecording(core.pool, "en", mic())
        rec.begin(); delay(300)
        repeat(3) { i ->
            val at = rec.pause()
            assertEquals(i + 1, opened); assertEquals(opened, released)
            val n = reads.get(); val bytes = rec.track.file.length()
            assertEquals(44 + (at * RATE * 2).toLong(), bytes)
            // Somebody else can use it meanwhile.
            mic().apply { start(object : Sound.Listener { override fun sound(x: ShortArray, n: Int) {}; override fun gap() {}; override fun warn(message: String) {} }); stop() }
            opened--; released--
            val m = reads.get(); assertTrue(m >= n)
            delay(700)
            assertEquals(m, reads.get()); assertEquals(bytes, rec.track.file.length())
            rec.resume(); delay(300)
            assertTrue("The pause is in the sound", rec.track.published - at * RATE < 0.65 * RATE)
        }
        rec.stop(); assertEquals(opened, released)
    }
    /** The language is found after the pause, and the words from before it stay. */
    @Test fun detectionGoesOnAfterAPause() {
        core.store.save("language", "en")
        val events = ArrayList<SpeechEvent>()
        val d = LiveDecoder(core.pool, "auto") { events += it }
        fun push(x: ShortArray) { for (k in x.indices step 4096) d.push(FloatArray(minOf(4096, x.size - k)) { x[k + it] / 32768f }) }
        val before: List<Word>
        try {
            push(clip.copyOfRange(13 * RATE, 14 * RATE)); d.settle() // Too little to be sure.
            before = words(events)
            push(clip.copyOf(12 * RATE)); d.finish()
        } finally { d.release() }
        val all = words(events)
        note("DETECTED ${all.joinToString(" ") { it.text }}")
        assertTrue(before.isNotEmpty())
        assertEquals(before, all.take(before.size))
        assertEquals("fa", events.filterIsInstance<SpeechEvent.Language>().last().lang)
        assertTrue(persian(text(events)) > 20)
    }
    /** The real microphone: off during a pause, and really on again when the notification resumes it in the background. */
    @Test fun resumesInTheBackground() = runBlocking {
        val ui = InstrumentationRegistry.getInstrumentation()
        val app = context.applicationContext as App
        for (p in listOf(android.Manifest.permission.RECORD_AUDIO, android.Manifest.permission.POST_NOTIFICATIONS)) ui.uiAutomation.grantRuntimePermission(context.packageName, p)
        lateinit var model: AppModel
        ui.runOnMainSync { model = AppModel(app, core, root); app.model = model }
        val audio = context.getSystemService(android.media.AudioManager::class.java)
        val shown = context.getSystemService(android.app.NotificationManager::class.java)
        suspend fun until(what: String, ok: () -> Boolean) { val end = SystemClock.elapsedRealtime() + 15_000; while (!ok()) { if (SystemClock.elapsedRealtime() > end) fail("Never: $what"); delay(50) } }
        suspend fun press(name: String) { delay(700); until(name) { shown.activeNotifications.any { n -> n.notification.actions?.any { it.title == name } == true } }
            shown.activeNotifications.flatMap { it.notification.actions.orEmpty().toList() }.first { it.title == name }.actionIntent.send() }
        androidx.test.core.app.ActivityScenario.launch(io.github.mohammadmrd.earshot.MainActivity::class.java).use {
            until("loaded") { model.loaded }
            ui.runOnMainSync { model.record() }; until("live") { model.mode == Mode.Live && model.guarded }
            assertEquals(1, audio.activeRecordingConfigurations.size)
            ui.uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_HOME)
            until("out of sight") { !model.visible }
            delay(6000) // Longer than Android's grace for an app that was just in front.
            press("Pause"); until("paused") { model.mode == Mode.Paused }
            until("microphone off") { audio.activeRecordingConfigurations.isEmpty() }
            delay(6000)
            press("Resume"); until("live") { model.mode == Mode.Live }
            val now = audio.activeRecordingConfigurations
            assertEquals(1, now.size); assertFalse("Android gives silence", now[0].isClientSilenced)
            press("Stop"); until("saved") { model.mode == Mode.Idle }
            assertEquals(1, model.session!!.pauses.size)
            assertTrue("${model.session!!.seconds}", model.session!!.seconds < 12)
            until("microphone off") { audio.activeRecordingConfigurations.isEmpty() }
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
