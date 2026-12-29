package io.github.mohammadmrd.earshot.ui

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.CancellationSignal
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import android.system.Os
import android.system.OsConstants
import android.system.StructPollfd
import io.github.mohammadmrd.earshot.core.Problem
import io.github.mohammadmrd.earshot.core.SpeechException
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.util.UUID
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch

/** One line that is fit to show, or null. */
fun title(s: String?) = s?.replace(Regex("\\p{Cntrl}+"), " ")?.trim()?.take(120)?.ifEmpty { null }
val Session.fileName get() = "${title(name.substringBeforeLast('.').replace(Regex("[/\\\\:*?\"<>|]"), "-"))?.take(80) ?: name} ${java.time.Instant.ofEpochMilli(at).atZone(java.time.ZoneId.systemDefault()).toLocalDate()}"

/** Files that other apps lend. Copies are at most [largest] bytes. */
class Imports(private val context: Context, private val root: File, private val largest: Long) {
    /** [audio]: what the transcript refers to. Null when only [source] can be read, and only for now. */
    class Taken(val title: String?, val audio: String?, val source: Uri)
    private fun folder(id: UUID) = File(root, "Files/$id")

    /** Makes sure that the file can be read later: by a lasting permission, or by a copy. */
    suspend fun take(uri: Uri, id: UUID): Taken = coroutineScope {
        val signal = CancellationSignal()
        val closer = launch(Dispatchers.Default, CoroutineStart.UNDISPATCHED) { try { awaitCancellation() } finally { signal.cancel() } }
        try {
            val title = try {
                context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null, signal)?.use { if (it.moveToFirst() && !it.isNull(0)) it.getString(0) else null }
            } catch (_: Exception) { null } ?: uri.lastPathSegment
            ensureActive()
            val lasting = try { context.contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION); true } catch (_: SecurityException) { false }
            if (lasting) return@coroutineScope Taken(title(title), uri.toString(), uri)
            val copied = try {
                (context.contentResolver.openFileDescriptor(uri, "r", signal) ?: throw SpeechException(Problem.Decode)).use { copy(it, folder(id)) }
            } catch (e: Exception) {
                drop(id)
                currentCoroutineContext().ensureActive()
                throw e as? SpeechException ?: SpeechException(Problem.Decode, cause = e)
            }
            if (copied) "Files/$id/audio".let { Taken(title(title), it, Uri.fromFile(File(root, it))) } else Taken(title(title), null, uri)
        } finally { closer.cancel() }
    }
    /** False when it is too large. What the other app says about the size is not to be relied on. */
    private suspend fun copy(from: ParcelFileDescriptor, dir: File): Boolean {
        dir.mkdirs()
        val part = File(dir, "part")
        val room = minOf(largest, root.usableSpace / 2)
        val poll = StructPollfd().apply { fd = from.fileDescriptor; events = OsConstants.POLLIN.toShort() }
        var idle = 0
        var size = 0L
        val input = FileInputStream(from.fileDescriptor)
        val whole = FileOutputStream(part).use { out ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                currentCoroutineContext().ensureActive()
                // A pipe can stay silent for ever, and reading it cannot be interrupted.
                if (Os.poll(arrayOf(poll), 250) == 0) { if (++idle > 120) throw SpeechException(Problem.Decode); continue }
                idle = 0
                val n = input.read(buffer)
                if (n < 0) break
                size += n
                if (size > room) return@use false
                out.write(buffer, 0, n)
            }
            out.fd.sync()
            true
        }
        if (whole && size == 0L) throw SpeechException(Problem.Decode)
        if (whole && part.renameTo(File(dir, "audio"))) return true
        drop(UUID.fromString(dir.name))
        return false
    }
    /** A copy that nothing refers to. */
    fun drop(id: UUID) { folder(id).deleteRecursively() }
    fun release(uri: Uri) { try { context.contentResolver.releasePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION) } catch (_: SecurityException) {} }
}
