package io.github.mohammadmrd.earshot.ui

import android.Manifest
import android.app.UiModeManager
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.SystemClock
import android.view.accessibility.AccessibilityManager
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.core.content.FileProvider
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
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.buffer
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.produceIn
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

enum class Mode { Idle, Starting, Live, Pausing, Paused, Resuming, Stopping, File }
enum class Screen { Main, History, Settings, Languages, About, Licences }
class Action(val label: String, val run: () -> Unit)
class Notice(val text: String, val bad: Boolean, val actions: List<Action>, val closed: () -> Unit)
class Toast(val text: String, val undo: (() -> Unit)?)
data class Install(val done: Long = 0, val total: Long = 1, val job: Job? = null, val error: String? = null, val soft: Boolean = false)
/** The words still being guessed: likely ones, and the loose end. */
data class Guess(val open: List<Word> = emptyList(), val tail: List<Word> = emptyList())

/** The state of the app. It lives as long as the process, so a recording outlives the window. For the main thread. */
class AppModel internal constructor(val context: Context, val core: SpeechCore, root: File, largest: Long = 2_000_000_000L,
    fetch: (suspend () -> Release?)? = null) {
    private val scope = MainScope()
    private val store = Transcripts(root)
    private val disk = Dispatchers.IO.limitedParallelism(1) // One after another, in order.
    private val prefs = context.getSharedPreferences("app", Context.MODE_PRIVATE)
    internal val updates = Updates(prefs, scope, context.packageManager.getPackageInfo(context.packageName, 0).versionName.orEmpty(), fetch)
    internal var dictations = 0
        set(value) { field = value; updateChecks() }
    private fun updateChecks() = updates.active(visible && mode == Mode.Idle && dictations == 0)

    val string = StringMotion()
    val player = Player(context, scope) { say("The audio cannot be played. The file may have been moved or deleted.", true) }
    private val imports = Imports(context, root, largest)
    val screens = mutableStateListOf(Screen.Main)

    var packs by mutableStateOf(core.packs.value)
        private set
    val installs = mutableStateMapOf<String, Install>()
    private val suggested = core.suggestedPack()
    var lang by mutableStateOf(prefs.getString("lang", null) ?: "auto")
        private set
    /** "system", "light" or "dark". */
    var theme by mutableStateOf(prefs.getString("theme", null) ?: "system")
        private set
    fun appearance(choice: String) { theme = choice; prefs.edit { putString("theme", choice) }; night() }
    /** From Android 12 on the system remembers it, for the window it shows before the app can draw. */
    private fun night() {
        if (Build.VERSION.SDK_INT >= 31) context.getSystemService(UiModeManager::class.java).setApplicationNightMode(
            when (theme) { "light" -> UiModeManager.MODE_NIGHT_NO; "dark" -> UiModeManager.MODE_NIGHT_YES; else -> UiModeManager.MODE_NIGHT_AUTO })
    }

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
    /** The seconds recorded, during a pause. */
    var pausedAt by mutableStateOf<Double?>(null)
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
    /** The transcripts on the disk have been read. */
    var loaded by mutableStateOf(false)
        private set
    /** The app's window can be seen. */
    var visible = false
        set(value) { field = value; keepSafe(); updateChecks() }
    /** Android lets the microphone run without a window. */
    var guarded = false
        set(value) { field = value; keepSafe() }
    /** The microphone permission has to be explained, and then asked for. */
    var asking by mutableStateOf(false)
        private set

    private var lag = 0.0 // The last Behind of this recording, exactly.
    private var before: UUID? = null // What was open, to go back to when nothing comes of a recording or file.
    /** The sound of a finished transcript is read again. Only a complete new text replaces the one in the list. */
    private var again = false
    private var recording: Recording? = null
    private var work: Job? = null
    private var saving: Job? = null
    private var toastJob: Job? = null
    private var toastGone: (() -> Unit)? = null
    private var waiting: UUID? = null // A file that came before there was a language.
    private var begun = 0L // The last start or resume, for double taps.
    private val turns = Turns(scope) { if (it) goOn() else rest() }
    private var written: CompletableDeferred<SpeechEvent.Paused>? = null // By the recognizer, up to the pause.
    private var passing by mutableStateOf<Notice?>(null) // About the microphone, and over with the next pause or resume.
    /** What the notification has to say, too. */
    val trouble get() = if (session?.id in unsaved) "The transcript could not be saved. Open Earshot." else notice?.takeIf { it === passing }?.text
    private var writing = 0L // How long the last transcript took to write.

    init {
        if (theme != "system") night() // Chosen in an earlier version.
        scope.launch {
            core.packs.collect { list ->
                packs = list
                if (lang != "auto" && installed.none { lang in it.langs }) choose("auto")
                animateString()
            }
        }
        scope.launch {
            val saved = withContext(disk) { store.load() }
            // While some transcripts cannot be read, their recordings would seem to have none.
            val found = withContext(Dispatchers.IO) { store.adopt(saved.all, if (saved.whole) core.unfinished().filter(store::isOld) else emptyList()) }
            sessions = (sessions + found).distinctBy { it.id }.sortedByDescending { it.at }
            loaded = true
            if (!saved.whole) say("Some transcripts could not be read from this device. Nothing was changed. Close Earshot and open it again.", true)
            else if (saved.damaged > 0) say("${if (saved.damaged == 1) "One transcript" else "${saved.damaged} transcripts"} could not be read. Recordings that belong to them are listed again.", true)
            // What had no transcript gets one now.
            found.filter { it.cut && it !in saved.all }.forEach { save(it) }
            next()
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
    val recordingNow get() = mode != Mode.Idle && mode != Mode.File
    /** Started and not ended yet, with a pause or without. */
    val underway get() = mode == Mode.Live || mode == Mode.Pausing || mode == Mode.Paused || mode == Mode.Resuming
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
    fun closeNotice(byUser: Boolean = true) { val n = notice; notice = null; if (byUser) { n?.closed?.invoke(); next() } }
    private fun fail(e: Throwable, more: String = "") = say(explain(e) + more, true, when ((e as? SpeechException)?.problem) {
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
        val first = !ready
        if (installs[file]?.job != null) return
        installs[file] = Install(total = pack.bytes)
        // From here at once: a job that is cancelled before it begins would never say so.
        val job = scope.launch(start = CoroutineStart.UNDISPATCHED) {
            try {
                core.install(file) { done, total -> scope.launch { installs[file]?.let { if (it.job != null) { installs[file] = it.copy(done = done, total = total.coerceAtLeast(1)); animateString() } } } }
                packs = core.packs.value // Together, or the offer would show for a moment again.
                installs -= file
                if (!prefs.contains("lang")) { choose(pack.langs.singleOrNull() ?: "auto"); string.pluck() }
                // The list of languages shows it, and so does the first Record key.
                if (screens.last() != Screen.Languages && !(first && screens.last() == Screen.Main)) toast("${pack.name} is ready for offline use.")
                next()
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
            Mode.Starting, Mode.Resuming, Mode.Stopping -> StringMotion.Mode.Busy
            Mode.Pausing, Mode.Paused -> StringMotion.Mode.Idle
            Mode.File -> StringMotion.Mode.Progress(progress)
            Mode.Idle -> offer?.let { installs[it.file] }?.takeIf { it.job != null }?.let { StringMotion.Mode.Progress(it.done.toFloat() / it.total) } ?: StringMotion.Mode.Idle
        }
    }
    private fun enter(m: Mode) { mode = m; updateChecks(); animateString() }

    // ---- recording ----
    fun press() {
        when (mode) {
            Mode.Idle -> record()
            // The second tap of a double tap on Record or Resume is not a Stop.
            Mode.Starting, Mode.Live -> if (settled) stop()
            Mode.Pausing, Mode.Paused, Mode.Resuming -> resume()
            Mode.File -> work?.cancel()
            Mode.Stopping -> {}
        }
    }
    /** The small key: Pause, and then Finish. */
    fun pressPause() { if (underway) turns.tapPause(SystemClock.elapsedRealtime()) }
    fun pressFinish() { if (underway && mode != Mode.Live && turns.tapFinish(SystemClock.elapsedRealtime())) stop() }
    private val settled get() = SystemClock.elapsedRealtime() - begun > 500
    private val allowed get() = context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
    fun record() {
        if (mode != Mode.Idle || !ready) return
        if (!allowed) { asking = true; return }
        player.pause()
        begin(Session(kind = Kind.Dictation, lang = lang.takeIf { it != "auto" }), Mode.Starting)
        val number = run
        work = scope.launch {
            val r = try { core.record(lang) } catch (e: CancellationException) { throw e } catch (e: Exception) { drop(); fail(e); return@launch }
            recording = r
            session = session?.copy(audio = "Recordings/${r.id}/audio.wav")
            r.events.collect(::on)
            // Nobody pressed Stop: it has reached its limit.
            if (run == number && underway) stop()
        }
    }
    /** From the notification: only the job it was made for. */
    fun end(what: String) {
        if (what == "run/$run") { if (mode == Mode.File) work?.cancel() else stop() }
        else if (what.startsWith("pack/")) cancelInstall(what.removePrefix("pack/"))
    }
    fun pause(what: String) { if (what == "run/$run") pause() }
    fun resume(what: String) { if (what == "run/$run") resume() }
    fun pause() { if (underway) turns.want(false) }
    fun resume() { if (underway) turns.want(true) }
    /** The microphone goes at once. The pause is there when the words before it are written, and exactly those are on the disk. */
    private suspend fun rest(): Boolean {
        val r = recording ?: return false
        dismissPassing()
        val end = CompletableDeferred<SpeechEvent.Paused>().also { written = it }
        string.level(0f)
        enter(Mode.Pausing)
        val at = try { r.pause() } catch (e: CancellationException) { throw e } catch (_: Exception) { null }
        currentCoroutineContext().ensureActive()
        if (at == null) { stop(); return false } // Which saves it, and says what is wrong.
        pausedAt = at; startedAt = null
        session = session?.let { it.copy(pauses = it.pauses + at) }
        session?.let { keep(it.copy(cut = true)) }
        val whole = end.await().whole
        saving?.cancel(); saving = null
        session?.let { s -> keep(if (whole) s.copy(seconds = at, pauses = s.pauses.filter { it < at }) else s.copy(cut = true)).join() }
        enter(Mode.Paused)
        return true
    }
    /** Nothing is written down before there is sound: more of it than the saved pause has says enough, see [Transcripts.adopt]. */
    private suspend fun goOn(): Boolean {
        val r = recording ?: return false
        val at = pausedAt ?: return false
        dismissPassing()
        if (!allowed) { failResuming(SpeechException(Problem.MicDenied)); return false }
        if (!guarded) RecordingService.start(context) // Android has ended it during the pause.
        enter(Mode.Resuming)
        try { r.resume() } catch (e: CancellationException) { throw e } catch (e: Exception) {
            currentCoroutineContext().ensureActive()
            enter(Mode.Paused); failResuming(e)
            return false
        }
        currentCoroutineContext().ensureActive()
        begun = SystemClock.elapsedRealtime()
        startedAt = begun - (at * 1000).toLong(); pausedAt = null
        enter(Mode.Live)
        keepSafe()
        return true
    }
    private fun failResuming(e: Exception) { fail(e, " The recording is still paused."); passing = notice }
    private fun dismissPassing() { if (notice != null && notice === passing) closeNotice(byUser = false) }
    /** Without a window or the service, Android would let the recording go on with silence. Better to end it and say so. */
    private fun keepSafe() {
        if (visible || guarded || mode != Mode.Live && mode != Mode.Starting) return
        val live = mode == Mode.Live
        stop()
        say(if (live) "The recording was stopped and saved, because Android did not let it go on in the background." else "The recording did not start, because Earshot was left too early.", true)
    }
    /** Files and downloads have lost the service that keeps them going. */
    fun unprotected() {
        guarded = false
        if (mode == Mode.File || downloading != null) say("Android has ended the work in the background. Keep Earshot open until it is done.")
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
        } else if (underway && r != null) {
            turns.end()
            enter(Mode.Stopping)
            scope.launch {
                var failed: Exception? = null
                val file = try { r.stop() } catch (e: Exception) {
                    failed = e
                    // Its sound is often there all the same.
                    core.unfinished().firstOrNull { it.parentFile?.name == r.id.toString() } ?: File(store.root, "Recordings/${r.id}/audio.wav").takeIf { it.exists() }
                }
                work?.join() // The last events.
                recording = null
                val length = if (file == null) 0.0 else withContext(Dispatchers.IO) { seconds(file) }
                val spoken = session?.words?.lastOrNull()?.end ?: 0.0
                session = session?.copy(audio = file?.toRelativeString(store.root), seconds = length, pauses = session?.pauses.orEmpty().filter { it < length },
                    missing = if (file == null) null else if (failed != null) (length - spoken).coerceAtLeast(1.0) else lag.takeIf { it > 0 })
                if (file == null && spoken == 0.0) drop() else finish()
                failed?.let(::fail)
            }
        }
    }

    private fun begin(s: Session, m: Mode) {
        closeNotice(byUser = false)
        before = session?.id; guess = Guess(); session = s; live = true; done = false; run++; behind = 0.0; lag = 0.0; progress = 0f; pausedAt = null
        begun = SystemClock.elapsedRealtime()
        player.open(null)
        enter(m)
        home()
        guarded = false
        RecordingService.start(context)
    }
    private fun finish() {
        guess = Guess(); live = false; done = true; startedAt = null; pausedAt = null; behind = 0.0
        saving?.cancel(); saving = null
        string.level(0f)
        enter(Mode.Idle)
        again = false
        session = session?.copy(cut = false)
        session?.let { keep(it); player.open(audioUri(it)) }
        string.pluck()
        scope.launch { delay(1500); done = false; next() }
    }
    private fun drop() {
        // What was saved on the way belongs to nothing now.
        session?.let { s ->
            sessions = sessions.filter { it.id != s.id }
            discard(s)
        }
        again = false
        guess = Guess(); live = false; startedAt = null; pausedAt = null
        session = sessions.firstOrNull { it.id == before }
        saving?.cancel(); saving = null
        enter(Mode.Idle)
        player.open(session?.let(::audioUri))
        next()
    }

    private fun on(e: SpeechEvent) {
        when (e) {
            SpeechEvent.Started -> if (mode == Mode.Starting) { startedAt = SystemClock.elapsedRealtime(); enter(Mode.Live) }
            is SpeechEvent.Level -> if (mode == Mode.Live) string.level(e.rms)
            is SpeechEvent.Partial -> guess = Guess(e.open, e.tail)
            is SpeechEvent.Commit -> edit { it + e.words }
            is SpeechEvent.Replace -> edit { Words(e.words) }
            SpeechEvent.Reset -> edit { Words() }
            is SpeechEvent.Paused -> { guess = Guess(); written?.complete(e) }
            is SpeechEvent.Language -> session = session?.copy(lang = e.lang)
            is SpeechEvent.MissingPack -> packs.firstOrNull { it.file == e.file && !it.installed }?.let { p ->
                say("This sounds like ${isolate(langName(e.lang))}, which is not downloaded yet.", actions = listOf(Action("Download ${megabytes(p.bytes)}") { go(Screen.Languages); install(p.file) }))
            }
            is SpeechEvent.Progress -> { progress = e.done; animateString() }
            is SpeechEvent.Behind -> { lag = e.seconds; if (abs(e.seconds - behind) >= 1 || e.seconds == 0.0) behind = e.seconds }
            // While stopping, the transcript itself says what is missing.
            is SpeechEvent.Warning -> if (mode != Mode.Stopping) { say(e.message); passing = notice }
        }
    }
    private fun edit(change: (Words) -> Words) {
        val s = session ?: return
        guess = Guess()
        session = s.copy(words = change(s.words))
        if (again || saving != null) return
        saving = scope.launch {
            // Hours of text take a while to write: never more than a small part of the time.
            delay(maxOf(5000, 20 * writing))
            saving = null
            if (live) session?.takeIf { it.words.isNotEmpty() }?.let { keep(it.copy(cut = true)) }
        }
    }

    // ---- files ----
    fun open(uri: Uri) {
        if (uri.scheme != "content") return fail(SpeechException(Problem.Decode)) // Nothing else can be meant for us.
        home()
        if (mode != Mode.Idle) return say("Finish the current transcription first, then open the file.")
        val s = Session(kind = Kind.File, lang = lang.takeIf { it != "auto" })
        // At once, and in a job of its own: access to it may end soon, and a stalled app must not hold up Cancel.
        val file = scope.async(Dispatchers.IO) { imports.take(uri, s.id) }
        if (ready) {
            begin(s, Mode.File)
            read("Transcription finished.") {
                try { file.await() } catch (e: Throwable) { file.cancel(); throw e }.let { f ->
                    session = session?.copy(title = f.title, audio = f.audio)
                    session?.let { keep(it.copy(cut = true)) }
                    if (f.audio == null) say("This file is too large to keep a copy, so it cannot be played here later.")
                    f.source
                }
            }
        } else {
            say("Download a language first. Then this file is transcribed.")
            scope.launch {
                val f = try { file.await() } catch (e: Exception) { return@launch fail(e) }
                val kept = s.copy(title = f.title, audio = f.audio ?: uri.toString(), cut = true, missing = 1.0)
                keep(kept)
                waiting = kept.id
                next()
            }
        }
    }
    private fun read(ended: String, prepare: suspend () -> Uri) {
        // From here at once: a job that is cancelled before it begins would never leave this mode.
        work = scope.launch(start = CoroutineStart.UNDISPATCHED) {
            try {
                val source = prepare()
                // In a job of its own, so that Cancel does not wait for a file that gives nothing.
                val events = core.transcribe(source, session!!.lang ?: lang).buffer(Channel.UNLIMITED).produceIn(scope)
                try { for (e in events) on(e) } finally { events.cancel() }
                val was = current()
                if (again && session!!.words.isEmpty() && was?.words?.isNotEmpty() == true) { session = was; say("Nothing was recognized this time. The earlier text is kept.") } else if (screens.last() != Screen.Main) toast(ended) // There the text itself is to be seen.
                finish()
            } catch (e: Exception) {
                val was = again
                if (was) session = current()?.let { it.copy(missing = it.missing ?: 1.0) } // The text there was is better than half of the new one.
                val kept = was || !session?.words.isNullOrEmpty()
                if (!was && kept) session = session?.copy(missing = 1.0)
                if (kept) finish() else drop()
                if (e is CancellationException) toast(if (was) "Stopped. The earlier text is kept." else if (kept) "Stopped. The text so far is kept." else "Transcription cancelled.") else fail(e)
            }
        }
    }
    /** The open transcript as the list has it. */
    private fun current() = sessions.firstOrNull { it.id == session?.id }

    // ---- what was cut short ----
    /** One at a time, whenever nothing else is going on: the file that waited for a language, then whatever an earlier process left. */
    private fun next() {
        if (mode != Mode.Idle || done || !loaded) return
        waiting?.let { id -> if (!ready) return; waiting = null; closeNotice(byUser = false); sessions.firstOrNull { it.id == id }?.let { return again(it, "Transcription finished.") } }
        if (notice != null) return
        val s = sessions.firstOrNull { it.cut && it.id != waiting } ?: return
        val id = s.id
        val text = if (s.kind == Kind.File) "Earshot closed before it had read “${isolate(s.name)}” to its end." else "A recording was cut short when Earshot closed: ${dayAndTime(context, s.at)}. Its ${clock(s.seconds)} of audio is safe."
        fun now() = sessions.firstOrNull { it.id == id }
        say(text, actions = listOf(
            Action("Transcribe") { if (!ready) go(Screen.Languages) else now()?.let { again(it, if (it.kind == Kind.File) "Transcription finished." else "Recording recovered.") } },
            Action("Delete") { now()?.let(::delete); next() },
        ), closed = { now()?.let { keep(it.copy(cut = false)) } }) // It stays in the list as incomplete.
    }
    private fun again(s: Session, ended: String) {
        val uri = audioUri(s)
        if (mode != Mode.Idle || uri == null) return
        begin(s.copy(words = Words(), missing = null, cut = false), Mode.File)
        again = true
        read(ended) { uri }
    }
    /** Reads the saved sound of an incomplete transcript from the start, and replaces its words. */
    fun finishText() { val s = session; if (ready && s != null) again(s, "The text is complete.") }

    // ---- history ----
    private fun keep(s: Session): Job {
        sessions = (sessions.filter { it.id != s.id } + s).sortedByDescending { it.at }
        return save(s)
    }
    private fun save(s: Session): Job {
        // The list of words belongs to this thread and grows.
        val copy = s.copy(words = Words(s.words))
        return scope.launch {
            val from = SystemClock.elapsedRealtime()
            val saved = withContext(disk) { try { store.save(copy); true } catch (_: IOException) { false } }
            writing = SystemClock.elapsedRealtime() - from
            unsaved = if (saved || sessions.none { it.id == s.id }) unsaved - s.id else unsaved + s.id
        }
    }
    fun retrySaving() = sessions.filter { it.id in unsaved }.forEach(::save)
    fun show(s: Session?) {
        if (mode != Mode.Idle) return
        // The list may have moved on since this was drawn.
        session = s?.let { old -> sessions.firstOrNull { it.id == old.id } }; live = false; guess = Guess()
        player.open(session?.let(::audioUri))
        if (session != null) home()
    }
    fun rename(id: UUID, name: String) {
        val title = title(name)
        if (session?.id == id) session = session?.copy(title = title)
        sessions.firstOrNull { it.id == id }?.let { keep(it.copy(title = title)) }
    }
    fun delete(s: Session) {
        val now = sessions.firstOrNull { it.id == s.id } ?: return
        if (live && session?.id == s.id) return
        val open = session?.id == s.id
        if (open) { player.open(null); session = null }
        sessions = sessions.filter { it.id != s.id }
        fun back() { if (sessions.none { it.id == now.id }) sessions = (sessions + now).sortedByDescending { it.at }; if (open) show(now) }
        scope.launch {
            // Settled on the disk before it is announced: a restart does not bring it back.
            val gone = withContext(disk) { try { store.trash(now); true } catch (_: IOException) { false } }
            if (!gone) { back(); return@launch say("“${isolate(now.name)}” could not be deleted. Try again.", true) }
            toast("“${isolate(now.name)}” deleted.", undo = {
                back()
                scope.launch { if (!withContext(disk) { try { store.restore(now); true } catch (_: IOException) { false } }) unsaved = unsaved + now.id }
            }) { discard(now) } // The sound goes once the undo is gone.
        }
    }
    /** From the disk, with its sound. What fails now is done at the next start. */
    private fun discard(s: Session) {
        val needed = s.audio != null && sessions.any { it.audio == s.audio } // By another transcript.
        scope.launch(disk) {
            try { store.trash(s) } catch (_: IOException) {}
            try { store.purge(s, sound = !needed) } catch (_: IOException) {}
            if (!needed) imports.drop(s.id)
        }
        if (s.audio?.startsWith("content:") == true && !needed) imports.release(Uri.parse(s.audio))
    }

    // ---- what to do with the text ----
    /** False, with a message, when Android cannot take it: the clipboard has little room. */
    fun copy(s: Session): Boolean {
        val copied = s.text.length <= PASSED && try {
            context.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText(s.name, s.text)); true
        } catch (_: RuntimeException) { false }
        if (!copied) say("This text is too long to copy. Use Save text or Share.", true)
        return copied
    }
    fun share(s: Session) {
        scope.launch {
            try {
                val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_SUBJECT, s.name)
                if (s.text.length <= PASSED) send.putExtra(Intent.EXTRA_TEXT, s.text)
                else { // As a file: a long text would not fit between two apps.
                    val file = File(context.cacheDir, "Shared/${s.fileName}.txt")
                    withContext(Dispatchers.IO) { file.parentFile!!.run { deleteRecursively(); mkdirs() }; file.writeText(s.text) }
                    val uri = FileProvider.getUriForFile(context, "${context.packageName}.shared", file)
                    send.putExtra(Intent.EXTRA_STREAM, uri).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION).clipData = ClipData.newRawUri(null, uri)
                }
                context.startActivity(Intent.createChooser(send, null).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION))
            } catch (e: Exception) { say("The text could not be shared. Use Save text.", true) }
        }
    }
    /** After the picker, which may have outlived the process. */
    fun export(id: UUID, to: Uri, sound: Boolean) {
        scope.launch {
            snapshotFlow { loaded }.first { it }
            sessions.firstOrNull { it.id == id }?.let { export(it, to, sound) }
        }
    }
    private fun export(s: Session, to: Uri, sound: Boolean) {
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
    /** Characters that surely fit through to another app. */
    private companion object { const val PASSED = 100_000 }
}
