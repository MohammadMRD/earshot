package io.github.mohammadmrd.earshot.core

import android.system.ErrnoException
import android.system.OsConstants
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.SocketException
import java.net.SocketTimeoutException
import java.net.URL
import java.net.UnknownHostException
import java.security.MessageDigest
import java.util.UUID
import java.util.zip.GZIPInputStream
import java.util.zip.ZipException
import javax.net.ssl.SSLException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject

/** [bytes] and [sha256] are those of the compressed download. */
internal data class Entry(val file: String, val name: String, val langs: List<String>, val bytes: Long, val sha256: String)

internal fun base(lang: String) = lang.substringBefore('-')

/** Language packs on disk, and small choices to remember. [catalog] is packs.json; [locales] are the user's languages, best first. */
internal class Store(val root: File, catalog: String, private val locales: () -> List<String>) {
    private val url: String
    val models: List<Entry>
    init {
        val json = JSONObject(catalog)
        url = json.getString("base")
        val list = json.getJSONArray("models")
        models = List(list.length()) { i ->
            val m = list.getJSONObject(i)
            val langs = m.getJSONArray("langs")
            Entry(m.getString("file"), m.getString("name"), List(langs.length(), langs::getString), m.getLong("bytes"), m.getString("sha256"))
        }
    }
    val folder = File(root, "Packs")
    val recordings = File(root, "Recordings")
    fun path(file: String) = File(folder, file)
    val installed: List<Entry> get() = models.filter { path(it.file).exists() }
    fun entry(file: String) = models.firstOrNull { it.file == file } ?: throw SpeechException(Problem.NoPack)

    fun saved(key: String): String? = try { File(root, key).readText() } catch (_: IOException) { null }
    fun save(key: String, value: String) {
        try {
            val part = File(root, "$key.${UUID.randomUUID()}")
            part.writeText(value)
            if (!part.renameTo(File(root, key))) part.delete()
        } catch (_: IOException) {} // Only a convenience.
    }
    /** The code this pack uses for a language: exact, else the variant picked before, else its first. */
    fun variant(pack: Entry, lang: String): String? {
        val tag = mapOf("nn" to "no-Nynorsk", "nb" to "no", "kmr" to "ku-Kurmanji", "ckb" to "ku-Sorani")[lang] ?: lang
        if (tag in pack.langs) return tag
        val all = pack.langs.filter { base(it) == tag }
        if (all.isEmpty()) return null
        return saved("variant-$tag")?.takeIf { it in all } ?: all.first()
    }
    /** The first of the user's languages that one of these packs has. */
    fun preferred(packs: List<Entry>): Pair<Entry, String>? {
        for (locale in locales()) for (pack in packs) variant(pack, base(locale))?.let { return pack to it }
        return packs.firstOrNull()?.let { it to it.langs[0] }
    }

    /** Appears under its name only when complete and verified. */
    suspend fun install(file: String, progress: (Long, Long) -> Unit) {
        val item = entry(file)
        if (path(file).exists()) return progress(item.bytes, item.bytes)
        withContext(Dispatchers.IO) {
            folder.mkdirs()
            // Parts left by a crash. Younger ones may belong to a download in progress.
            folder.listFiles()?.forEach { if (it.extension == "part" && it.lastModified() < System.currentTimeMillis() - 86_400_000) it.delete() }
            val download = File(folder, "${UUID.randomUUID()}.part")
            val unpacked = File(folder, "${UUID.randomUUID()}.part")
            try {
                download(item, download, progress)
                unpack(download, unpacked)
                currentCoroutineContext().ensureActive()
                if (!unpacked.renameTo(path(file))) throw IOException("Cannot save the language pack.")
                progress(item.bytes, item.bytes)
            } catch (e: Exception) {
                currentCoroutineContext().ensureActive() // A closed connection after cancelling is not "offline".
                throw problem(e)
            } finally {
                download.delete(); unpacked.delete()
            }
        }
    }
    private suspend fun download(item: Entry, to: File, progress: (Long, Long) -> Unit) = coroutineScope {
        val http = URL("$url${item.file}.gz").openConnection() as HttpURLConnection
        // Reading blocks: only closing the connection ends it at once.
        val closer = launch(Dispatchers.Default, start = CoroutineStart.UNDISPATCHED) { try { awaitCancellation() } finally { http.disconnect() } }
        try {
            http.connectTimeout = 20_000
            http.readTimeout = 30_000
            http.setRequestProperty("Accept-Encoding", "identity") // The file is compressed already, and hashed that way.
            val code = http.responseCode
            if (code !in 200..299) throw SpeechException(Problem.Http, "HTTP $code")
            val hash = MessageDigest.getInstance("SHA-256")
            var size = 0L
            http.inputStream.use { from ->
                to.outputStream().use { out ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        ensureActive()
                        val n = from.read(buffer)
                        if (n < 0) break
                        size += n
                        if (size > item.bytes) throw SpeechException(Problem.Integrity) // Not our file: stop before it fills the disk.
                        hash.update(buffer, 0, n)
                        out.write(buffer, 0, n)
                        progress(size, item.bytes)
                    }
                }
            }
            if (size != item.bytes || hash.digest().joinToString("") { "%02x".format(it) } != item.sha256) throw SpeechException(Problem.Integrity)
        } finally { closer.cancel(); http.disconnect() }
    }
    private suspend fun unpack(from: File, to: File) {
        GZIPInputStream(from.inputStream(), 64 * 1024).use { input ->
            to.outputStream().use { out ->
                val buffer = ByteArray(256 * 1024)
                while (true) {
                    currentCoroutineContext().ensureActive()
                    val n = input.read(buffer)
                    if (n < 0) break
                    out.write(buffer, 0, n)
                }
                out.fd.sync()
            }
        }
    }
}

internal fun problem(e: Throwable): Exception = when {
    e is CancellationException || e is SpeechException -> e as Exception
    generateSequence(e) { it.cause }.take(5).any { it is ErrnoException && it.errno == OsConstants.ENOSPC } -> SpeechException(Problem.DiskFull, cause = e)
    e is ZipException -> SpeechException(Problem.Integrity, cause = e)
    e is UnknownHostException || e is SocketException || e is SocketTimeoutException || e is SSLException || e is java.net.ProtocolException -> SpeechException(Problem.Offline, cause = e)
    else -> SpeechException(Problem.Engine, e.message, e)
}
