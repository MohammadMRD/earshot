package io.github.mohammadmrd.earshot.ui

import android.Manifest
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.SystemClock
import android.provider.OpenableColumns
import android.view.accessibility.AccessibilityManager
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.edit
import io.github.mohammadmrd.earshot.RecordingService
import io.github.mohammadmrd.earshot.core.Pack
import io.github.mohammadmrd.earshot.core.Problem
import io.github.mohammadmrd.earshot.core.Recording
import io.github.mohammadmrd.earshot.core.SpeechCore
import io.github.mohammadmrd.earshot.core.SpeechEvent
import io.github.mohammadmrd.earshot.core.SpeechException
import io.github.mohammadmrd.earshot.core.Word
import java.io.File
import java.io.IOException
import java.util.UUID
import kotlin.math.abs
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

enum class Mode { Idle, Starting, Live, Stopping, File }
enum class Screen { Main, History, Languages, About, Licences }
class Action(val label: String, val run: () -> Unit)
class Notice(val text: String, val bad: Boolean, val actions: List<Action>, val closed: () -> Unit)
class Toast(val text: String, val undo: (() -> Unit)?)
data class Install(val done: Long = 0, val total: Long = 1, val job: Job? = null, val error: String? = null, val soft: Boolean = false)
/** The words still being guessed: likely ones, and the loose end. */
data class Guess(val open: List<Word> = emptyList(), val tail: List<Word> = emptyList())

/** The state of the app. It lives as long as the process, so a recording outlives the window. For the main thread. */
class AppModel(val context: Context, val core: SpeechCore, root: File) {
    private val scope = MainScope()
    private val store = Transcripts(root)
    private val disk = Dispatchers.IO.limitedParallelism(1) // One after another, in order.
    private val prefs = context.getSharedPreferences("app", Context.MODE_PRIVATE)
    val string = StringMotion()
    val player = Player(context, scope) { say("The audio cannot be played. The file may have been moved or deleted.", true) }
    val screens = mutableStateListOf(Screen.Main)

    var packs by mutableStateOf(core.packs.value)
        private set
    val installs = mutableStateMapOf<String, Install>()
    private val suggested = core.suggestedPack()
    var lang by mutableStateOf(prefs.getString("lang", null) ?: "auto")
        private set

    var mode by mutableStateOf(Mode.Idle)
        private set
    /** For a moment after something finished. */
    var done by mutableStateOf(false)
        private set
    /** Counts recordings and files, so that a press can tell which one it was meant for. */
    var run by mutableIntStateOf(0)
        private set
    var progress by mutableFloatStateOf(0f)
        private set
    var behind by mutableDoubleStateOf(0.0)
        private set
    /** On the clock of SystemClock.elapsedRealtime(). */
    var startedAt by mutableStateOf<Long?>(null)
        private set
    /** The open transcript. */
    var session by mutableStateOf<Session?>(null)
        private set
    /** Words are arriving in it. */
    var live by mutableStateOf(false)
        private set
    var guess by mutableStateOf(Guess())
        private set
    var sessions by mutableStateOf(emptyList<Session>())
        private set
    var unsaved by mutableStateOf(emptySet<UUID>())
        private set
    var notice by mutableStateOf<Notice?>(null)
        private set
    var toast by mutableStateOf<Toast?>(null)
        private set
    /** The microphone permission has to be explained, and then asked for. */
    var asking by mutableStateOf(false)
        private set

    private var lag = 0.0 // The last Behind of this recording, exactly.
    private var before: Session? = null // What was open, to go back to when nothing comes of a recording or file.
    /** The transcript on disk while its sound is read again. Only a complete new text replaces it. */
    private var old: Session? = null
    private var recording: Recording? = null
    private var work: Job? = null
    private var saving: Job? = null
    private var toastJob: Job? = null
    private var toastGone: (() -> Unit)? = null
    private var waiting: Uri? = null // A file that came before there was a language.
    private val declined = HashSet<File>()
    private var begun = 0L

    init {
        scope.launch {
            core.packs.collect { list ->
                packs = list
                if (lang != "auto" && installed.none { lang in it.langs }) choose("auto")
                animateString()
            }
        }
        scope.launch {
            val saved = withContext(disk) { store.load() }
            sessions = (sessions + saved).distinctBy { it.id }.sortedByDescending { it.at }
            offerUnfinished()
        }
    }

    val installed get() = packs.filter { it.installed }
    val ready get() = packs.any { it.installed }
    /** The language offered while none is installed; one being downloaded takes the suggestion's place. */
    val offer: Pack? get() {
        if (ready || mode != Mode.Idle) return null
        val file = installs.entries.firstOrNull { it.value.job != null }?.key ?: suggested
        return packs.firstOrNull { it.file == file } ?: packs.firstOrNull()
    }
    val recordingNow get() = mode == Mode.Starting || mode == Mode.Live || mode == Mode.Stopping
    val downloading get() = installs.entries.firstOrNull { it.value.job != null }?.let { (file, i) -> packs.first { it.file == file } to i }
    fun audioUri(s: Session): Uri? = s.audio?.let { if (s.ownsAudio) Uri.fromFile(File(store.root, it)) else Uri.parse(it) }

    // ---- moving around ----
    fun go(to: Screen) { if (screens.last() != to) screens += to }
    fun back() { if (screens.size > 1) screens.removeAt(screens.lastIndex) }
    fun home() { while (screens.size > 1) screens.removeAt(screens.lastIndex) }

    // ---- messages ----
    private fun explain(e: Throwable) = when ((e as? SpeechException)?.problem) {
        Problem.Offline -> "No connection. Connect to the internet for this one download, then try again."
        Problem.Http -> "The download server did not answer properly. Try again in a few minutes."
        Problem.Integrity -> "The download arrived damaged, so it was discarded. Try again."
        Problem.DiskFull -> "Not enough space on this device. Free some space, then try again."
        Problem.NoPack -> "No downloaded language fits. Open Languages and download one."
        Problem.MicDenied -> "Microphone access is off. Turn it on for Earshot in the system settings, under Permissions."
        Problem.MicMissing -> "No microphone found. Connect one, then press Record."
        Problem.MicBusy -> "The microphone gives no sound. Another app may be using it. End a call or another recording, then try again."
        Problem.Decode -> "This file could not be read as audio. Try another format, such as MP3, M4A or WAV."
        Problem.Engine, null -> "Something went wrong" + (e.message?.let { ": $it" } ?: ".")
    }
    fun say(text: String, bad: Boolean = false, actions: List<Action> = emptyList(), closed: () -> Unit = {}) { notice = Notice(text, bad, actions, closed) }
    fun closeNotice(byUser: Boolean = true) { val n = notice; notice = null; if (byUser) n?.closed?.invoke() }
    private fun fail(e: Throwable) = say(explain(e), true, when ((e as? SpeechException)?.problem) {
        Problem.MicDenied -> listOf(Action("Open settings") {
            context.startActivity(Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        })
        Problem.NoPack -> listOf(Action("Languages") { go(Screen.Languages) })
        else -> emptyList()
    })
    private fun toast(text: String, undo: (() -> Unit)? = null, gone: (() -> Unit)? = null) {
        // A plain message must not end an undo; a second deletion joins the first.
        val first = toast?.undo
        if (first != null) {
            if (undo == null) return say(text)
            val end = toastGone
            toastGone = { end?.invoke(); gone?.invoke() }
            toast = Toast("Transcripts deleted.") { first(); undo() }
        } else {
            toastGone = gone
            toast = Toast(text, undo?.let { f -> { toastGone = null; dismissToast(); f() } })
        }
        toastJob?.cancel()
        toastJob = scope.launch { delay(patience(if (undo == null) 4000 else 8000, undo != null)); dismissToast() }
    }
    /** Longer for people who have asked the system for more time. */
    private fun patience(ms: Int, controls: Boolean): Long {
        if (Build.VERSION.SDK_INT < 29) return ms.toLong()
        val flags = AccessibilityManager.FLAG_CONTENT_TEXT or if (controls) AccessibilityManager.FLAG_CONTENT_CONTROLS else 0
        return context.getSystemService(AccessibilityManager::class.java).getRecommendedTimeoutMillis(ms, flags).toLong()
    }
    fun dismissToast() { toastJob?.cancel(); toast = null; toastGone?.invoke(); toastGone = null }

    // ---- languages ----
    fun choose(code: String) { lang = code; prefs.edit { putString("lang", code) } }
    fun install(file: String) {
        val pack = packs.firstOrNull { it.file == file } ?: return
        if (installs[file]?.job != null) return
        val first = !ready
        installs[file] = Install(total = pack.bytes)
        val job = scope.launch {
            try {
                core.install(file) { done, total -> scope.launch { installs[file]?.let { if (it.job != null) { installs[file] = it.copy(done = done, total = total.coerceAtLeast(1)); animateString() } } } }
                packs = core.packs.value // Together, or the offer would show for a moment again.
                installs -= file
                if (first) { choose(pack.langs.singleOrNull() ?: "auto"); string.pluck() }
                toast("${pack.name} is ready for offline use.")
                waiting?.let { waiting = null; closeNotice(); open(it) }
            } catch (_: CancellationException) { installs[file] = Install(error = "Download cancelled.", soft = true)
            } catch (e: Exception) { installs[file] = Install(error = explain(e)) }
            animateString()
        }
        installs[file]?.let { if (job.isActive) installs[file] = it.copy(job = job) }
        animateString()
        RecordingService.start(context)
    }
    fun cancelInstall(file: String) { installs[file]?.job?.cancel() }
    /** A recording or file is using this language now. */
    fun inUse(p: Pack) = mode != Mode.Idle && (lang == "auto" || lang in p.langs || session?.lang in p.langs)
    fun remove(file: String) { scope.launch { try { core.remove(file) } catch (e: Exception) { installs[file] = Install(error = explain(e)) } } }

    // ---- the string shows what the app is doing ----
    private fun animateString() {
        string.mode = when (mode) {
            Mode.Live -> StringMotion.Mode.Live
            Mode.Starting, Mode.Stopping -> StringMotion.Mode.Busy
            Mode.File -> StringMotion.Mode.Progress(progress)
            Mode.Idle -> offer?.let { installs[it.file] }?.takeIf { it.job != null }?.let { StringMotion.Mode.Progress(it.done.toFloat() / it.total) } ?: StringMotion.Mode.Idle
        }
    }
    private fun enter(m: Mode) { mode = m; animateString() }

    // ---- recording ----
    fun press() {
        when (mode) {
            Mode.Idle -> record()
            // The second tap of a double tap on Record is not a Stop.
            Mode.Starting, Mode.Live -> if (SystemClock.elapsedRealtime() - begun > 500) stop()
            Mode.File -> work?.cancel()
            Mode.Stopping -> {}
        }
    }
    private val allowed get() = context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
    fun record() {
        if (mode != Mode.Idle || !ready) return
        if (!allowed) { asking = true; return }
        player.pause()
        val s = Session(kind = Kind.Dictation, lang = lang.takeIf { it != "auto" })
        begin(s, Mode.Starting)
        work = scope.launch {
            val r = try { core.record(lang) } catch (e: CancellationException) { throw e } catch (e: Exception) { drop(); fail(e); return@launch }
            recording = r
            session = session?.copy(recording = r.id)
            r.events.collect(::on)
        }
    }
    fun asked(granted: Boolean) {
        asking = false
        if (granted) record() else fail(SpeechException(Problem.MicDenied))
    }
    fun notNow() { asking = false }
    fun stop() {
        val r = recording
        if (mode == Mode.Starting) { // Nothing was shown as recorded yet, so this cancels.
            work?.cancel(); r?.cancel(); recording = null; drop()
        } else if (mode == Mode.Live && r != null) {
            enter(Mode.Stopping)
            scope.launch {
                val file = try { r.stop() } catch (e: Exception) { fail(e); null }
                work?.join() // The last events.
                recording = null
                session = session?.copy(audio = file?.toRelativeString(store.root), seconds = file?.let(::seconds) ?: 0.0, missing = lag.takeIf { it > 0 && file != null })
                if (file == null && session?.words.isNullOrEmpty()) drop() else finish()
            }
        }
    }
    private fun seconds(wav: File) = ((wav.length() - 44) / 32000.0).coerceAtLeast(0.0)

    private fun begin(s: Session, m: Mode) {
        closeNotice(byUser = false)
        before = session; guess = Guess(); session = s; live = true; done = false; run++; behind = 0.0; lag = 0.0; progress = 0f
        begun = SystemClock.elapsedRealtime()
        player.open(null)
        enter(m)
        home()
        RecordingService.start(context)
    }
    private fun finish() {
        guess = Guess(); live = false; done = true; startedAt = null; behind = 0.0
        saving?.cancel(); saving = null
        string.level(0f)
        enter(Mode.Idle)
        session?.let { keep(it); player.open(audioUri(it)) }
        string.pluck()
        scope.launch { delay(1500); done = false; offerUnfinished() }
    }
    private fun drop() {
        // What was saved on the way belongs to nothing now.
        session?.let { s -> if (s.id != before?.id && sessions.any { it.id == s.id }) { sessions = sessions.filter { it.id != s.id }; scope.launch(disk) { store.delete(s) } } }
        guess = Guess(); live = false; startedAt = null; session = before
        saving?.cancel(); saving = null
        enter(Mode.Idle)
        player.open(before?.let(::audioUri))
        scope.launch { offerUnfinished() }
    }

    private fun on(e: SpeechEvent) {
        when (e) {
            SpeechEvent.Started -> if (mode == Mode.Starting) { startedAt = SystemClock.elapsedRealtime(); enter(Mode.Live) }
            is SpeechEvent.Level -> if (mode == Mode.Live) string.level(e.rms)
            is SpeechEvent.Partial -> guess = Guess(e.open, e.tail)
            is SpeechEvent.Commit -> edit { it + e.words }
            is SpeechEvent.Replace -> edit { e.words }
            SpeechEvent.Reset -> edit { emptyList() }
            is SpeechEvent.Language -> session = session?.copy(lang = e.lang)
            is SpeechEvent.MissingPack -> packs.firstOrNull { it.file == e.file && !it.installed }?.let { p ->
                say("This sounds like ${isolate(langName(e.lang))}, which is not downloaded yet.", actions = listOf(Action("Download ${megabytes(p.bytes)}") { go(Screen.Languages); install(p.file) }))
            }
            is SpeechEvent.Progress -> { progress = e.done; animateString() }
            is SpeechEvent.Behind -> { lag = e.seconds; if (abs(e.seconds - behind) >= 1 || e.seconds == 0.0) behind = e.seconds }
            // While stopping, the transcript itself says what is missing.
            is SpeechEvent.Warning -> if (mode != Mode.Stopping) say(e.message)
        }
    }
    private fun edit(change: (List<Word>) -> List<Word>) {
        val s = session ?: return
        guess = Guess()
        session = s.copy(words = change(s.words))
        if (old != null || saving != null) return
        saving = scope.launch {
            delay(5000)
            saving = null
            // Marked as cut short: that is what it is if the process ends here.
            if (live) session?.takeIf { it.words.isNotEmpty() }?.let { keep(if (it.kind == Kind.File) it.copy(missing = 1.0) else it) }
        }
    }

    // ---- files ----
    fun open(uri: Uri) {
        if (uri.scheme != "content") return fail(SpeechException(Problem.Decode)) // Nothing else can be meant for us.
        home()
        if (mode != Mode.Idle) return say("Finish the current transcription first, then open the file.")
        if (!ready) { waiting = uri; return say("Download a language first. Then this file is transcribed.", closed = { waiting = null }) }
        begin(Session(kind = Kind.File, lang = lang.takeIf { it != "auto" }), Mode.File)
        read("Transcription finished.") {
            val (title, size) = withContext(Dispatchers.IO) { describe(uri) }
            session = session?.copy(title = title)
            val s = session!!
            val lasting = try { context.contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION); true } catch (_: SecurityException) { false }
            // Other apps lend a shared file only for a moment. A copy can be played later, too.
            val own = if (lasting || size !in 1..COPIED) null else withContext(Dispatchers.IO) { copy(uri, "Files/${s.id}/${File(title ?: "audio").name}") }
            session = session?.copy(audio = own ?: uri.toString())
        }
    }
    private fun describe(uri: Uri): Pair<String?, Long> = try {
        context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use {
            if (it.moveToFirst()) (if (it.isNull(0)) null else it.getString(0)) to (if (it.isNull(1)) -1L else it.getLong(1)) else null
        }
    } catch (_: Exception) { null } ?: (uri.lastPathSegment to -1L)
    private fun copy(from: Uri, to: String): String? {
        val file = File(store.root, to)
        return try {
            file.parentFile!!.mkdirs()
            context.contentResolver.openInputStream(from)!!.use { i -> file.outputStream().use { i.copyTo(it) } }
            to
        } catch (_: Exception) { file.parentFile?.deleteRecursively(); null }
    }
    private fun read(ended: String, prepare: suspend () -> Unit = {}) {
        work = scope.launch {
            try {
                prepare()
                val s = session!!
                core.transcribe(audioUri(s)!!, s.lang ?: lang).collect(::on)
                val was = old
                if (was != null && session!!.words.isEmpty() && was.words.isNotEmpty()) { session = was; say("Nothing was recognized this time. The earlier text is kept.") } else toast(ended)
                old = null
                finish()
            } catch (e: Exception) {
                val was = old
                if (was != null) session = was // The text there was is better than half of the new one.
                old = null
                val kept = was != null || !session?.words.isNullOrEmpty()
                if (was == null && kept) session = session?.copy(missing = 1.0)
                val s = session
                if (kept) finish() else { drop(); if (s?.ownsAudio == true) withContext(kotlinx.coroutines.NonCancellable + disk) { store.delete(s) } }
                if (e is CancellationException) toast(if (was != null) "Stopped. The earlier text is kept." else if (kept) "Stopped. The text so far is kept." else "Transcription cancelled.") else fail(e)
            }
        }
    }

    // ---- a recording cut short ----
    private suspend fun offerUnfinished() {
        val f = core.unfinished().firstOrNull { it !in declined } ?: return
        if (mode != Mode.Idle || notice != null) return
        say("A recording was cut short when Earshot closed: ${dayAndTime(context, f.lastModified())}. Its ${clock(seconds(f))} of audio is safe.", actions = listOf(
            Action("Transcribe") { recover(f) },
            Action("Discard") { scope.launch { withContext(disk) { f.parentFile?.deleteRecursively() }; offerUnfinished() } },
        ), closed = { declined += f }) // Offered again at the next start.
    }
    private fun recover(f: File) {
        if (mode != Mode.Idle) return
        if (!ready) return go(Screen.Languages)
        scope.launch {
            val id = try { UUID.fromString(f.parentFile!!.name) } catch (_: IllegalArgumentException) { null }
            val known = sessions.firstOrNull { id != null && it.recording == id }
            val length = seconds(f)
            val path = "Recordings/${UUID.randomUUID()}/${f.name}"
            val s = (known ?: Session(kind = Kind.Dictation, at = f.lastModified(), recording = id))
                .let { it.copy(audio = path, seconds = length, missing = (length - (it.words.lastOrNull()?.end ?: 0.0)).coerceAtLeast(1.0)) }
            // To a folder of its own, where it is an ordinary recording with some text missing.
            val moved = withContext(disk) {
                val to = File(store.root, path)
                to.parentFile!!.mkdirs()
                f.renameTo(to).also { if (it) f.parentFile?.deleteRecursively() }
            }
            if (!moved) return@launch fail(IOException("The recording could not be moved."))
            keep(s)
            again(s, "Recording recovered.")
        }
    }
    private fun again(s: Session, ended: String) {
        if (mode != Mode.Idle) return
        begin(s.copy(words = emptyList(), missing = null), Mode.File)
        old = s
        read(ended)
    }
    /** Reads the saved sound of an incomplete transcript from the start, and replaces its words. */
    fun finishText() { val s = session; if (ready && s?.audio != null) again(s, "The text is complete.") }

    // ---- history ----
    private fun keep(s: Session) {
        sessions = (sessions.filter { it.id != s.id } + s).sortedByDescending { it.at }
        save(s)
    }
    private fun save(s: Session) {
        scope.launch {
            val saved = withContext(disk) { try { store.save(s); true } catch (_: IOException) { false } }
            unsaved = if (saved) unsaved - s.id else unsaved + s.id
        }
    }
    fun retrySaving() = sessions.filter { it.id in unsaved }.forEach(::save)
    fun show(s: Session?) {
        if (mode != Mode.Idle) return
        session = s; live = false; guess = Guess()
        player.open(s?.let(::audioUri))
        if (s != null) home()
    }
    fun rename(s: Session, name: String) {
        val title = name.trim().ifEmpty { null }
        if (session?.id == s.id) session = session?.copy(title = title)
        sessions.firstOrNull { it.id == s.id }?.let { keep(it.copy(title = title)) }
    }
    fun delete(s: Session) {
        if (live && session?.id == s.id) return
        val open = session?.id == s.id
        if (open) { player.open(null); session = null }
        sessions = sessions.filter { it.id != s.id }
        toast("“${isolate(s.name)}” deleted.", undo = { keep(s); if (open) show(s) }) { scope.launch(disk) { store.delete(s) } } // From the disk only once the undo is gone.
    }

    // ---- what to do with the text ----
    fun copy(s: Session) = context.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText(s.name, s.text))
    fun export(s: Session, to: Uri, sound: Boolean) {
        scope.launch {
            try {
                withContext(Dispatchers.IO) {
                    (context.contentResolver.openOutputStream(to, "wt") ?: throw IOException("The file cannot be written.")).use { out ->
                        if (sound) File(store.root, s.audio!!).inputStream().use { it.copyTo(out) }
                        else out.write("${s.name}\n${dayAndTime(context, s.at, exact = true)}\n\n${s.text}\n".toByteArray())
                    }
                }
                toast("Saved.")
            } catch (e: Exception) { fail(e) }
        }
    }
    private companion object { const val COPIED = 300_000_000L }
}
