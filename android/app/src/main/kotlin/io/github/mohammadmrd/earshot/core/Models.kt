package io.github.mohammadmrd.earshot.core

import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** Native memory with several users: freed when the last one releases it. Read-only while in use. */
internal class Handle(private var ptr: Long, private val free: (Long) -> Unit) {
    private var users = 1
    val pointer: Long get() = ptr.also { check(it != 0L) { "Released" } }
    @Synchronized fun retain() = apply { check(users > 0); users++ }
    @Synchronized fun release() { if (--users == 0) { free(ptr); ptr = 0 } }
    @get:Synchronized val shared: Boolean get() = users > 1
}

/** Shares loaded models between recordings, and keeps them ten minutes after their last use so that the next one starts at once. */
internal class ModelPool(val store: Store, private val asset: (String) -> ByteArray, private val scope: CoroutineScope, private val idle: Long = 600_000) {
    private class Kept(val handle: Handle, var used: Long)
    private val kept = HashMap<String, Kept>()
    private var sweep: Job? = null
    val loaded: Int get() = synchronized(kept) { kept.size }

    /** The engine reads this one from a path. */
    private val vad: File by lazy {
        val bytes = asset("silero_vad.onnx")
        File(store.root, "silero_vad.onnx").also { file ->
            if (!file.exists() || !file.readBytes().contentEquals(bytes)) {
                val part = File(store.root, "silero_vad.part")
                part.writeBytes(bytes)
                check(part.renameTo(file)) { "Cannot prepare the recognizer." }
            }
        }
    }
    /** The caller releases what it gets. */
    fun model(pack: Entry): Handle = get(pack.file) {
        // Two workers at most, and never spin a second worker on a single core.
        val big = Native.pinToBigCores()
        val threads = if (big == 1 || Runtime.getRuntime().availableProcessors() == 1) 1 else 2
        Handle(Native.load(store.path(pack.file).path, vad.path, asset("tinypar.tpar"), threads), Native::free)
    }
    fun listener(): Handle = get("lid") { Handle(Native.lidLoad(asset("tinylid.bin"), asset("silero_vad.onnx")), Native::lidFree) }
    fun forget(key: String) = synchronized(kept) { kept.remove(key)?.handle?.release(); Unit }
    private fun get(key: String, make: () -> Handle): Handle = synchronized(kept) {
        val entry = kept.getOrPut(key) { Kept(make(), 0) }
        entry.used = now()
        if (sweep == null) sweep = scope.launch { while (true) { delay(idle / 10); if (!expire(idle)) break } }
        entry.handle.retain()
    }
    /** For memory pressure: everything not in use. */
    fun trim() { expire(0) }
    private fun expire(age: Long): Boolean = synchronized(kept) {
        val all = kept.values.iterator()
        while (all.hasNext()) {
            val entry = all.next()
            if (entry.handle.shared) entry.used = now()
            else if (now() - entry.used >= age) { all.remove(); entry.handle.release() }
        }
        if (kept.isEmpty() && age > 0) sweep = null
        kept.isNotEmpty()
    }
    private fun now() = System.nanoTime() / 1_000_000
}
