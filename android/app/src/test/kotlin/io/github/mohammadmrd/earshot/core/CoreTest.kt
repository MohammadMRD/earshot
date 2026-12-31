package io.github.mohammadmrd.earshot.core

import com.sun.net.httpserver.HttpServer
import java.io.ByteArrayOutputStream
import java.io.File
import java.net.InetSocketAddress
import java.nio.file.Files
import java.security.MessageDigest
import java.util.concurrent.Executors
import java.util.zip.GZIPOutputStream
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.sin
import kotlin.math.sqrt
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class CoreTest {
    private val dir: File = Files.createTempDirectory("earshot").toFile()
    @After fun clean() { dir.deleteRecursively() }

    private fun pack(file: String, bytes: Int, sha: String, langs: String = "\"en\"") = """{"file":"$file","name":"$file","langs":[$langs],"bytes":$bytes,"sha256":"$sha"}"""
    private fun sha(b: ByteArray) = MessageDigest.getInstance("SHA-256").digest(b).joinToString("") { "%02x".format(it) }
    private suspend fun fails(problem: Problem, body: suspend () -> Unit) {
        try { body() } catch (e: SpeechException) { assertEquals(problem, e.problem); return }
        fail("Expected $problem")
    }

    @Test fun downloads() = runBlocking {
        val model = ByteArray(300_000) { (it * 31 % 251).toByte() }
        val good = ByteArrayOutputStream().also { o -> GZIPOutputStream(o).use { it.write(model) } }.toByteArray()
        val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        server.executor = Executors.newCachedThreadPool { Thread(it).apply { isDaemon = true } }
        server.createContext("/") { http ->
            val name = http.requestURI.path.removePrefix("/").removeSuffix(".tzf.gz")
            try {
                when (name) {
                    "gone" -> http.sendResponseHeaders(404, -1)
                    "slow" -> { http.sendResponseHeaders(200, 0); repeat(2000) { http.responseBody.write(ByteArray(1000)); http.responseBody.flush(); Thread.sleep(20) } }
                    "long" -> { http.sendResponseHeaders(200, 0); repeat(100) { http.responseBody.write(ByteArray(100_000)) } }
                    "bad" -> { http.sendResponseHeaders(200, good.size.toLong()); http.responseBody.write(good.clone().also { it[good.size / 2]++ }) }
                    else -> { http.sendResponseHeaders(200, good.size.toLong()); http.responseBody.write(good) }
                }
            } catch (_: java.io.IOException) {} finally { http.close() }
        }
        server.start()
        val models = listOf("good", "gone", "slow", "long", "bad").joinToString { pack("$it.tzf", good.size.coerceAtLeast(if (it == "slow") 5_000_000 else 0), sha(good)) }
        val store = Store(dir, """{"base":"http://127.0.0.1:${server.address.port}/","models":[$models]}""") { listOf("en") }
        try {
            fails(Problem.NoPack) { store.install("unknown.tzf") { _, _ -> } }
            fails(Problem.Http) { store.install("gone.tzf") { _, _ -> } }
            fails(Problem.Integrity) { store.install("bad.tzf") { _, _ -> } }
            fails(Problem.Integrity) { store.install("long.tzf") { _, _ -> } }
            val begun = CompletableDeferred<Unit>()
            val slow = launch(Dispatchers.Default) { store.install("slow.tzf") { n, _ -> if (n > 0) begun.complete(Unit) } }
            withTimeout(5000) { begun.await(); slow.cancelAndJoin() }
            assertEquals("Something was left behind", 0, store.folder.list()!!.size)
            // Twice at once must also give one good file.
            List(2) { async(Dispatchers.Default) { store.install("good.tzf") { _, _ -> } } }.forEach { it.await() }
            assertArrayEquals(model, store.path("good.tzf").readBytes())
            assertEquals(listOf("good.tzf"), store.folder.list()!!.toList())
            assertEquals(listOf("good.tzf"), store.installed.map { it.file })
        } finally { server.stop(0) }
        store.path("good.tzf").delete()
        fails(Problem.Offline) { store.install("good.tzf") { _, _ -> } }
    }

    @Test fun languages() {
        val store = Store(dir, """{"base":"x","models":[${pack("a", 1, "", "\"en\",\"ru\"")},${pack("uz", 1, "", "\"uz-Latn\",\"uz-Cyrl\"")},${pack("ku", 1, "", "\"ku-Sorani\"")}]}""") { listOf("xx-XX", "uz-UZ", "en-US") }
        assertEquals("uz" to "uz-Latn", store.preferred(store.models)!!.let { it.first.file to it.second })
        store.save("variant-uz", "uz-Cyrl")
        assertEquals("uz-Cyrl", store.variant(store.models[1], "uz"))
        assertEquals("ku-Sorani", store.variant(store.models[2], "ckb"))
        assertNull(store.variant(store.models[0], "fa"))
    }

    @Test fun trackSurvivesACrash() {
        val file = File(dir, "a.wav")
        val track = Track(file)
        val x = ShortArray(1000) { (it - 500).toShort() }
        track.append(x, 1000); track.pad(3000); track.append(x, 500)
        assertEquals(3500, track.published)
        assertArrayEquals(FloatArray(1000) { (it - 500) / 32768f }, track.read(0, 1000), 0f)
        assertTrue(track.read(1000, 2000).all { it == 0f })
        // Never closed: the header still says nothing is there.
        assertTrue(Track.repair(file))
        javax.sound.sampled.AudioSystem.getAudioInputStream(file).use { assertEquals(3500L, it.frameLength); assertEquals(16000f, it.format.sampleRate, 0f) }
        track.close(); track.release()
        assertFalse(Track.repair(File(dir, "b.wav").apply { writeBytes(ByteArray(44)) }))
    }

    @Test fun savedTrackNeedsNoRepair() {
        val file = File(dir, "a.wav")
        val track = Track(file)
        for (n in listOf(700, 1700)) {
            track.append(ShortArray(700) { it.toShort() }, 700); track.pad(n); track.save()
            javax.sound.sampled.AudioSystem.getAudioInputStream(file).use { assertEquals(n.toLong(), it.frameLength) }
            assertFalse(track.ended)
        }
        track.close(); track.release()
    }

    private class Heard : Sound.Listener {
        val all = java.util.concurrent.ConcurrentLinkedQueue<Short>()
        override fun sound(x: ShortArray, n: Int) { for (i in 0 until n step 500) all += x[i] }
        override fun gap() {}
        override fun warn(message: String) {}
        fun soon(ok: () -> Boolean) { val end = System.nanoTime() + 5_000_000_000L; while (!ok()) { assertTrue(System.nanoTime() < end); Thread.sleep(5) } }
    }
    /** A call holds the microphone: after a pause its silence is not taken for sound, as it is at the start of a recording. */
    @Test fun silencedMicrophoneDoesNotGoOn() {
        for (unknown in listOf<() -> Boolean?>({ null }, { throw IllegalStateException() })) {
            val silenced = java.util.concurrent.atomic.AtomicReference<() -> Boolean?> { false }
            val value = java.util.concurrent.atomic.AtomicInteger(1)
            val failing = java.util.concurrent.atomic.AtomicBoolean()
            val mic = Mic { object : Mic.Input {
                override fun read(x: ShortArray): Int { Thread.sleep(5); if (failing.getAndSet(false)) return -1; x.fill(value.get().toShort()); return x.size }
                override fun silenced() = silenced.get()()
                override fun release() {}
            } }
            val to = Heard()
            mic.start(to); to.soon { to.all.isNotEmpty() }; mic.stop(); to.all.clear()
            // Never known: not accepted, however long it takes.
            silenced.set(unknown); value.set(2); mic.start(to)
            Thread.sleep(1500); assertTrue(to.all.isEmpty())
            silenced.set { true }; Thread.sleep(100); mic.stop(); assertTrue(to.all.isEmpty())
            // The first read fails, and the microphone that is opened next is silenced, too.
            failing.set(true); mic.start(to)
            Thread.sleep(700); assertTrue(to.all.isEmpty())
            value.set(3); Thread.sleep(100); silenced.set { false }; to.soon { to.all.isNotEmpty() }; mic.stop()
            assertTrue(to.all.all { it == 3.toShort() })
        }
    }
    /** The route changes before Android has answered: the answer for the new input says nothing about the old one. */
    @Test fun confirmationCountsForItsOwnInput() {
        var opened = 0
        val mic = Mic { val input = ++opened; var reads = 0; object : Mic.Input {
            override fun read(x: ShortArray): Int { Thread.sleep(5); if (input == 2 && ++reads > 5) return -1; x.fill(input.toShort()); return x.size }
            override fun silenced() = if (input == 2) null else false
            override fun release() {}
        } }
        val to = Heard()
        mic.start(to); to.soon { to.all.isNotEmpty() }; mic.stop(); to.all.clear()
        mic.start(to); to.soon { to.all.isNotEmpty() }; mic.stop()
        assertEquals(3, opened)
        assertTrue(to.all.all { it == 3.toShort() })
    }
    /** A quiet room is not a call, and what is said before Android answers is not lost. */
    @Test fun quietMicrophoneGoesOnWithAllItsSound() {
        var known = false
        var reads = 0
        val mic = Mic { object : Mic.Input {
            override fun read(x: ShortArray): Int { Thread.sleep(5); x.fill(reads++.toShort()); return x.size }
            override fun silenced() = if (known && reads > 5) false else null
            override fun release() {}
        } }
        val to = Heard()
        mic.start(to); to.soon { to.all.isNotEmpty() }; mic.stop(); to.all.clear()
        known = true; reads = 0; mic.start(to); to.soon { to.all.size > 8 }; mic.stop()
        assertEquals(List(to.all.size) { it.toShort() }, to.all.toList())
        assertEquals(0.toShort(), to.all.first()) // Silence, and kept.
    }

    @Test fun wavLimit() {
        val n = Track.LIMIT
        val header = Track.header(n)
        assertEquals(36L + 2L * n, header.getInt(4).toLong() and 0xffffffffL)
        assertEquals(2L * n, header.getInt(40).toLong() and 0xffffffffL)
    }

    @Test fun resampling() {
        for (rate in listOf(8000, 11025, 22050, 44100, 48000, 96000)) {
            val r = Resampler(rate)
            val x = FloatArray(rate * 2) { (0.5 * sin(2 * PI * 1000 * it / rate)).toFloat() }
            val y = (x.indices step 777).flatMap { r.run(x.copyOfRange(it, minOf(x.size, it + 777))).toList() } + r.end().toList()
            assertTrue("$rate gives ${y.size}", abs(y.size - 32000) <= 2)
            // The tone keeps its strength and its place, whatever the blocks.
            for (i in 200 until 31800) assertEquals("$rate at $i", 0.5 * sin(2 * PI * 1000 * i / 16000), y[i].toDouble(), 0.01)
        }
        // What 16 kHz cannot hold must be gone, not folded down.
        val high = Resampler(48000).run(FloatArray(48000) { sin(2 * PI * 11000 * it / 48000).toFloat() })
        assertTrue(sqrt(high.drop(200).sumOf { (it * it).toDouble() } / (high.size - 200)) < 0.01)
    }

    @Test fun samples() {
        val s = Samples()
        repeat(100) { k -> s.add(FloatArray(1000) { (k * 1000 + it).toFloat() }) }
        s.drop(12_345)
        assertEquals(87_655, s.size)
        assertEquals(12_345f, s.data[0], 0f); assertEquals(99_999f, s.data[s.size - 1], 0f)
    }
}
