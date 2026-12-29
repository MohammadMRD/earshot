package io.github.mohammadmrd.earshot.ui

import android.util.AtomicFile
import androidx.compose.runtime.Immutable
import io.github.mohammadmrd.earshot.core.Word
import java.io.File
import java.util.UUID
import org.json.JSONArray
import org.json.JSONObject

enum class Kind { Dictation, File }

/** One transcript. */
@Immutable
data class Session(
    val id: UUID = UUID.randomUUID(),
    val at: Long = System.currentTimeMillis(),
    val kind: Kind,
    val title: String? = null,
    val lang: String? = null,
    val words: List<Word> = emptyList(),
    /** A path inside the app's folder, or the address of a file that belongs to the user. */
    val audio: String? = null,
    val seconds: Double = 0.0,
    /** The engine's name for the recording's folder; ties a recording cut short to the text saved before. */
    val recording: UUID? = null,
    /** Seconds of sound that got no text, because recognition ended before the sound did. */
    val missing: Double? = null,
) {
    val name get() = title ?: if (kind == Kind.File) "File" else "Dictation"
    val duration get() = if (seconds > 0) seconds else words.lastOrNull()?.end ?: 0.0
    val text by lazy(LazyThreadSafetyMode.PUBLICATION) { plain(words) }
    /** Earshot made this file, so it goes when the transcript goes. */
    val ownsAudio get() = audio != null && !audio.startsWith("content:")
}

private fun Session.toJson() = JSONObject().put("id", id.toString()).put("at", at).put("kind", kind.name).putOpt("title", title).putOpt("lang", lang)
    .put("words", JSONArray().also { all -> for (w in words) all.put(JSONArray().put(w.text).put(w.start).put(w.end).put(w.join)) })
    .putOpt("audio", audio).put("seconds", seconds).putOpt("recording", recording?.toString()).putOpt("missing", missing).toString()

private fun session(json: JSONObject): Session {
    fun text(key: String) = if (json.isNull(key)) null else json.getString(key)
    val words = json.getJSONArray("words")
    return Session(
        UUID.fromString(json.getString("id")), json.getLong("at"), Kind.valueOf(json.getString("kind")), text("title"), text("lang"),
        List(words.length()) { i -> words.getJSONArray(i).let { Word(it.getString(0), it.getDouble(1), it.getDouble(2), it.getBoolean(3)) } },
        text("audio"), json.getDouble("seconds"), text("recording")?.let(UUID::fromString), if (json.isNull("missing")) null else json.getDouble("missing"),
    )
}

/** One JSON file for each transcript, so that a write can never damage another. Every call reads or writes the disk. */
class Transcripts(val root: File) {
    private val folder = File(root, "Transcripts")
    private fun file(id: UUID) = AtomicFile(File(folder, "$id.json"))
    fun load(): List<Session> = (folder.listFiles { f -> f.extension == "json" } ?: emptyArray())
        .mapNotNull { f -> try { session(JSONObject(String(AtomicFile(f).readFully()))) } catch (_: Exception) { null } }.sortedByDescending { it.at }
    fun save(s: Session) {
        folder.mkdirs()
        val f = file(s.id)
        val out = f.startWrite()
        try { out.write(s.toJson().toByteArray()); f.finishWrite(out) } catch (e: Exception) { f.failWrite(out); throw e }
    }
    fun delete(s: Session) {
        file(s.id).delete()
        if (s.ownsAudio) File(root, s.audio!!).parentFile?.deleteRecursively()
    }
}
