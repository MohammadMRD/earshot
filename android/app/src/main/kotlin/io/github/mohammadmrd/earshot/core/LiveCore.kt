package io.github.mohammadmrd.earshot.core

import android.Manifest
import android.content.ComponentCallbacks2
import android.content.Context
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.net.Uri
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.channels.trySendBlocking
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.channelFlow
import kotlinx.coroutines.withContext

class LiveCore internal constructor(private val context: Context, root: File) : SpeechCore {
    constructor(context: Context) : this(context.applicationContext, context.applicationContext.noBackupFilesDir)

    private fun asset(name: String) = context.assets.open(name).use { it.readBytes() }
    internal val store = Store(root, String(asset("packs.json"))) {
        val all = context.resources.configuration.locales
        List(all.size()) { all[it].toLanguageTag() }
    }
    internal val pool = ModelPool(store, ::asset, CoroutineScope(SupervisorJob() + Dispatchers.IO))
    private val state = MutableStateFlow(list())
    override val packs: StateFlow<List<Pack>> = state

    /** Sound of dictation into other apps. What a killed process left here goes when the next one starts. */
    private val passing = File(root, "Dictation").apply { deleteRecursively() }

    init {
        context.registerComponentCallbacks(object : ComponentCallbacks2 {
            override fun onTrimMemory(level: Int) { if (level >= ComponentCallbacks2.TRIM_MEMORY_BACKGROUND) pool.trim() }
            override fun onConfigurationChanged(config: Configuration) {}
            @Deprecated("Deprecated in Java") override fun onLowMemory() = pool.trim()
        })
    }
    private fun list(): List<Pack> {
        val here = store.installed.map { it.file }.toSet()
        return store.models.map { Pack(it.file, it.name, it.langs, it.bytes, it.file in here) }
    }
    @Synchronized private fun refresh() { state.value = list() }
    override fun suggestedPack(): String = store.preferred(store.models)?.first?.file ?: "en-ru-uk.tzf"
    override suspend fun install(file: String, progress: (done: Long, total: Long) -> Unit) {
        try { store.install(file, progress) } finally { withContext(NonCancellable + Dispatchers.IO) { refresh() } }
    }
    override suspend fun remove(file: String) = withContext(Dispatchers.IO) {
        val path = store.path(store.entry(file).file)
        pool.forget(file)
        if (!path.delete() && path.exists()) throw SpeechException(Problem.Engine, "Cannot remove the language pack.")
        refresh()
    }
    override suspend fun record(lang: String): Recording { allowed(); return record(lang, Mic()) }
    override suspend fun dictate(lang: String): Recording { allowed(); return record(lang, Mic(), keep = false) }
    private fun allowed() {
        if (context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) throw SpeechException(Problem.MicDenied)
        if (!context.packageManager.hasSystemFeature(PackageManager.FEATURE_MICROPHONE)) throw SpeechException(Problem.MicMissing)
    }
    internal suspend fun record(lang: String, sound: Sound, keep: Boolean = true): Recording {
        var made: DiskRecording? = null
        try { withContext(Dispatchers.IO) { made = (if (keep) DiskRecording(pool, lang, sound) else DiskRecording(pool, lang, sound, folder = passing, keep = false)).also { it.begin() } } }
        // Also when cancelled just after it began: nobody would hold it.
        catch (e: Throwable) { made?.cancel(); throw problem(e) }
        return made!!
    }
    override fun transcribe(source: Uri, lang: String): Flow<SpeechEvent> = channelFlow {
        val thread = decodingThread()
        try {
            withContext(thread) {
                try { Native.pinToBigCores() } catch (e: LinkageError) { throw problem(e) }
                val job = currentCoroutineContext()
                val media = Media(context, source)
                val check = { job.ensureActive() }
                try { transcribeFile(pool, lang, media.duration, check, { trySendBlocking(it).getOrThrow() }) { media.read(check, it) } }
                catch (e: Exception) { throw problem(e) }
            }
        } finally { thread.close() }
    }
    override suspend fun unfinished(): List<File> = withContext(Dispatchers.IO) { DiskRecording.unfinished(store) }
}
