package io.github.mohammadmrd.earshot.ui

import androidx.compose.runtime.Immutable
import io.github.mohammadmrd.earshot.core.Word
import java.io.File
import java.io.IOException
import java.util.UUID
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
) {
    val name get() = title ?: if (kind == Kind.File) "File" else "Dictation"
    val duration get() = if (seconds > 0) seconds else words.lastOrNull()?.end ?: 0.0
    val text by lazy(LazyThreadSafetyMode.PUBLICATION) { plain(words) }
    /** Earshot made this file, so it goes when the transcript goes. */
    val ownsAudio get() = audio != null && !audio.startsWith("content:")
}

private fun Session.toJson() = JSONObject().put("id", id.toString()).put("at", at).put("kind", kind.name).putOpt("title", title).putOpt("lang", lang)
    .put("words", JSONArray().also { all -> for (w in words) all.put(JSONArray().put(w.text).put(w.start).put(w.end).put(w.join)) })
    .putOpt("audio", audio).put("seconds", seconds).putOpt("missing", missing).put("cut", cut).toString()

private fun session(json: JSONObject): Session {
    fun text(key: String) = if (json.isNull(key)) null else json.getString(key)
    val words = json.getJSONArray("words")
    return Session(
        UUID.fromString(json.getString("id")), json.getLong("at"), Kind.valueOf(json.getString("kind")), text("title"), text("lang"),
        Words(List(words.length()) { i -> words.getJSONArray(i).let { Word(it.getString(0), it.getDouble(1), it.getDouble(2), it.getBoolean(3)) } }),
        text("audio"), json.getDouble("seconds"), if (json.isNull("missing")) null else json.getDouble("missing"), json.optBoolean("cut"),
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
    /** Copies of shared files from before this start. Later ones may belong to a transcript that is not written yet. */
    private val copies = File(root, "Files").listFiles().orEmpty()

    /** Finishes what an earlier process began, and returns the transcripts with the number of those that cannot be read. */
    fun load(): Pair<List<Session>, Int> {
        val files = folder.listFiles().orEmpty()
        for (f in files) when (f.extension) {
            "part" -> f.delete()
            "deleted" -> try { purge(read(f)) } catch (_: Exception) {}
        }
        var bad = 0
        val all = files.filter { it.extension == "json" }.mapNotNull { f -> try { read(f) } catch (e: Exception) {
            bad++
            // Put aside, so that it is kept but not complained about at every start.
            if (e !is IOException) f.renameTo(File(f.path + ".bad"))
            null
        } }
        // Copies of shared files that no transcript came to need.
        val used = all.mapNotNull { it.audio }.toSet()
        if (bad == 0 && files.none { it.extension == "bad" }) for (dir in copies) if (used.none { it.startsWith("Files/${dir.name}/") }) dir.deleteRecursively()
        return all to bad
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
    fun purge(s: Session) {
        s.audio?.let { own.matchEntire(it) }?.let { m ->
            val dir = File(root, "${m.groupValues[1]}/${m.groupValues[2]}")
            if (!dir.deleteRecursively() && dir.exists()) throw IOException("Cannot delete the audio.")
        }
        file(s.id, "deleted").delete(); file(s.id).delete()
    }
    /** Only a folder that belongs to one transcript is ever deleted. */
    private val own = Regex("(Recordings|Files)/([0-9a-f]{8}-[0-9a-f-]{27})/[^/]+")
}
