package io.github.mohammadmrd.earshot.ui

import androidx.compose.runtime.Immutable
import io.github.mohammadmrd.earshot.core.Word
import java.io.File
import java.io.IOException
import java.util.UUID
import kotlin.math.roundToLong
import org.json.JSONArray
import org.json.JSONObject

enum class Kind { Dictation, File }

/** Words that only grow: every version is a view of the same store, so that adding to hours of text copies nothing. For one thread. */
class Words private constructor(private val all: ArrayList<Word>, override val size: Int) : AbstractList<Word>(), RandomAccess {
    constructor(words: List<Word> = emptyList()) : this(ArrayList(words), words.size)
    override fun get(index: Int) = if (index < size) all[index] else throw IndexOutOfBoundsException()
    operator fun plus(more: List<Word>): Words {
        val to = if (all.size == size) all else ArrayList(this)
        to.addAll(more)
        return Words(to, to.size)
    }
    /** [before] with more at the end. */
    fun continues(before: Words) = all === before.all && size >= before.size
    override fun equals(other: Any?) = if (other is Words) size == other.size && (all === other.all || super.equals(other)) else super.equals(other)
    override fun hashCode() = size
}

/** One transcript. */
@Immutable
data class Session(
    val id: UUID = UUID.randomUUID(),
    val at: Long = System.currentTimeMillis(),
    val kind: Kind,
    val title: String? = null,
    val lang: String? = null,
    val words: Words = Words(),
    /** A path inside the app's folder, or the address of a file that belongs to the user. */
    val audio: String? = null,
    val seconds: Double = 0.0,
    /** Seconds of sound that got no text, because recognition ended before the sound did. */
    val missing: Double? = null,
    /** Saved on the way. Whoever finds this on disk knows that the app ended before the text did. */
    val cut: Boolean = false,
    /** Where the recording was paused, in seconds of its sound. */
    val pauses: List<Double> = emptyList(),
) {
    val name get() = title ?: if (kind == Kind.File) "File" else "Dictation"
    val duration get() = if (seconds > 0) seconds else words.lastOrNull()?.end ?: 0.0
    val text by lazy(LazyThreadSafetyMode.PUBLICATION) { plain(words) }
    /** Earshot made this file, so it goes when the transcript goes. */
    val ownsAudio get() = audio != null && !audio.startsWith("content:")
}

private fun Session.toJson() = JSONObject().put("id", id.toString()).put("at", at).put("kind", kind.name).putOpt("title", title).putOpt("lang", lang)
    .put("words", JSONArray().also { all -> for (w in words) all.put(JSONArray().put(w.text).put(w.start).put(w.end).put(w.join)) })
    .putOpt("audio", audio).put("seconds", seconds).putOpt("missing", missing).put("cut", cut)
    .apply { if (pauses.isNotEmpty()) put("pauses", JSONArray(pauses)) }.toString()

private fun session(json: JSONObject): Session {
    fun text(key: String) = if (json.isNull(key)) null else json.getString(key)
    val words = json.getJSONArray("words")
    return Session(
        UUID.fromString(json.getString("id")), json.getLong("at"), Kind.valueOf(json.getString("kind")), text("title"), text("lang"),
        Words(List(words.length()) { i -> words.getJSONArray(i).let { Word(it.getString(0), it.getDouble(1), it.getDouble(2), it.getBoolean(3)) } }),
        text("audio"), json.getDouble("seconds"), if (json.isNull("missing")) null else json.getDouble("missing"), json.optBoolean("cut"),
        json.optJSONArray("pauses")?.let { all -> List(all.length(), all::getDouble) }.orEmpty(),
    )
}

/** Seconds in a recording of ours. */
fun seconds(wav: File) = ((wav.length() - 44) / 32000.0).coerceAtLeast(0.0)

/**
 * One JSON file for each transcript, so that a write can never damage another. The audio stays where it was made, in a
 * folder of its own that the transcript names. Every call reads or writes the disk.
 */
class Transcripts(val root: File) {
    private val folder = File(root, "Transcripts")
    private fun file(id: UUID, end: String = "json") = File(folder, "$id.$end")
    private fun File.moveTo(to: File) { if (!renameTo(to)) throw IOException("Cannot rename $name.") }
    private fun read(f: File) = session(JSONObject(f.readText()))
    /** Null when it is there but cannot be listed, which is not the same as empty. */
    private fun list(name: String) = File(root, name).let { it.listFiles()?.toList() ?: if (it.exists()) null else emptyList() }
    // What an earlier process has left. Only that is read, recovered or cleaned up: anything newer is still in use.
    private val files = list("Transcripts")
    private val copies = list("Files").orEmpty()
    private val recordings = list("Recordings").orEmpty().map { it.name }.toSet()
    fun isOld(recording: File) = recording.parentFile?.name in recordings

    /** [damaged]: how many were put aside. [whole]: false when the disk did not give all of them, so that nothing may be concluded from what is missing. */
    class Loaded(val all: List<Session>, val damaged: Int, val whole: Boolean)
    /** Finishes what an earlier process began. */
    fun load(): Loaded {
        if (files == null) return Loaded(emptyList(), 0, false)
        val damaged = mutableListOf<File>()
        var whole = true
        val living = files.filter { it.extension == "json" }
        val all = living.mapNotNull { f -> try { read(f) } catch (_: IOException) { whole = false; null } catch (_: Exception) { damaged += f; null } }
        if (!whole) return Loaded(all, damaged.size, false)
        // Kept, but not complained about at every start.
        for (f in damaged) f.renameTo(File(f.path + ".bad"))
        val used = all.mapNotNull { it.audio }.toSet()
        for (f in files) when (f.extension) {
            "part" -> f.delete()
            // One that was written again after the deletion lives.
            "deleted" -> if (living.any { it.nameWithoutExtension == f.nameWithoutExtension }) f.delete()
                else try { read(f).let { purge(it, sound = it.audio !in used) } } catch (_: Exception) {}
        }
        // Copies of shared files that no transcript came to need.
        if (damaged.isEmpty() && files.none { it.extension == "bad" }) for (dir in copies) if (used.none { it.startsWith("Files/${dir.name}/") }) dir.deleteRecursively()
        return Loaded(all, damaged.size, true)
    }
    private fun frames(seconds: Double) = (seconds * 16000).roundToLong()
    /** Everything an earlier process did not finish: with its sound, and how much of that has no text. */
    fun adopt(saved: List<Session>, sound: List<File>): List<Session> {
        val named = saved.mapNotNull { it.audio }.toSet()
        val lost = sound.map { it to it.toRelativeString(root) }.filter { it.second !in named }
            .map { (f, path) -> Session(at = f.lastModified(), kind = Kind.Dictation, audio = path, cut = true) }
        return (saved + lost).map { old ->
            val length = if (old.ownsAudio && old.kind == Kind.Dictation) seconds(File(root, old.audio!!)) else 0.0
            // It went on after a pause, and the app ended before that was written down. A single sample more tells.
            val s = if (!old.cut && old.seconds > 0 && frames(length) > frames(old.seconds)) old.copy(cut = true, pauses = old.pauses + old.seconds) else old
            if (!s.cut) return@map s
            s.copy(seconds = length, pauses = s.pauses.filter { it < length }, missing = (length - (s.words.lastOrNull()?.end ?: 0.0)).coerceAtLeast(1.0))
        }
    }
    /** Returns when it is safely on the disk; else the version before is still there. */
    fun save(s: Session) {
        folder.mkdirs()
        val part = file(s.id, "part")
        try {
            part.outputStream().use { it.write(s.toJson().toByteArray()); it.fd.sync() }
            part.moveTo(file(s.id))
        } catch (e: Exception) { part.delete(); throw e }
    }
    /** Out of the list for good, unless [restore] comes first. */
    fun trash(s: Session) { if (file(s.id).exists()) file(s.id).moveTo(file(s.id, "deleted")) }
    fun restore(s: Session) { file(s.id, "deleted").let { if (it.exists()) it.moveTo(file(s.id)) else save(s) } }
    /** The sound first: a name without sound would be a broken transcript, and sound without a name comes back at the next start. */
    fun purge(s: Session, sound: Boolean = true) {
        if (sound) s.audio?.let { own.matchEntire(it) }?.let { m ->
            val dir = File(root, "${m.groupValues[1]}/${m.groupValues[2]}")
            if (!dir.deleteRecursively() && dir.exists()) throw IOException("Cannot delete the audio.")
        }
        file(s.id, "deleted").delete(); file(s.id).delete()
    }
    /** Only a folder that belongs to one transcript is ever deleted. */
    private val own = Regex("(Recordings|Files)/([0-9a-f]{8}-[0-9a-f-]{27})/[^/]+")
}
