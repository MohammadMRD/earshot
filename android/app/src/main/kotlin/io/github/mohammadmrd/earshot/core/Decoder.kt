package io.github.mohammadmrd.earshot.core

import org.json.JSONArray
import org.json.JSONObject

internal const val RATE = 16000
internal typealias Emit = (SpeechEvent) -> Unit

/** A growing block of samples that can also lose its beginning. */
internal class Samples {
    var data = FloatArray(RATE); private set
    var size = 0; private set
    fun add(x: FloatArray, from: Int = 0, n: Int = x.size - from) {
        if (size + n > data.size) data = data.copyOf(maxOf(size + n, data.size * 2))
        x.copyInto(data, size, from, from + n)
        size += n
    }
    fun drop(n: Int) { if (n > 0) { data.copyInto(data, 0, n, size); size -= n } }
    fun clear() { size = 0; if (data.size > 10 * RATE) data = FloatArray(RATE) }
}

private val Word.isBreak get() = text.all { it == '\n' }
private fun JSONArray?.words(offset: Double): List<Word> = if (this == null) emptyList() else List(length()) { i ->
    val w = getJSONObject(i)
    Word(w.getString("text"), w.getDouble("start") + offset, w.getDouble("end") + offset, w.optBoolean("join"))
}
private fun parsed(json: ByteArray?) = JSONArray(String(json ?: error("The recognizer returned no data."), Charsets.UTF_8))
private fun events(json: ByteArray?): List<JSONObject> = parsed(json).let { a -> List(a.length(), a::getJSONObject) }

/** Which language and pack to recognize with. For "auto", tinylid hears the first speech, as in web/public/engine.js. */
internal class LanguageChoice(pool: ModelPool, requested: String, private val emit: Emit) {
    private val store = pool.store
    private val installed = store.installed
    var pack: Entry; private set
    var lang: String; private set
    private var listener: Handle? = null
    private var step = 0
    private var searched = 0
    private val found = Samples()
    private var confirmed = false
    private var missing = ""
    private var known = true
    init {
        if (requested != "auto") {
            pack = installed.firstOrNull { requested in it.langs } ?: throw SpeechException(Problem.NoPack)
            lang = requested
            if ('-' in lang) store.save("variant-" + base(lang), lang)
            emit(SpeechEvent.Language(lang, null))
        } else {
            val last = store.saved("language")
            val home = installed.firstOrNull { last in it.langs }
            if (last != null && home != null) { pack = home; lang = last }
            else { val (p, l) = store.preferred(installed) ?: throw SpeechException(Problem.NoPack); pack = p; lang = l; known = false }
            listener = pool.listener()
            emit(SpeechEvent.Language(lang, 0f))
        }
    }
    fun release() { listener?.release(); listener = null }
    val listening get() = listener != null && step < steps.size
    fun speech(x: FloatArray, from: Int, n: Int): FloatArray = Native.lidSpeech(listener!!.pointer, x, from, n)
    /** Live: called with everything heard so far, of which only the new part is searched for speech. True: another language, start over with it. */
    fun hear(x: Samples, last: Boolean): Boolean {
        if (!listening || (!last && x.size - searched < RATE)) return false
        found.add(speech(x.data, searched, x.size - searched)); searched = x.size
        val before = pack.file to lang
        val (seconds, threshold) = steps[step]
        if (found.size >= seconds * RATE) { step++; detect(found.data, seconds * RATE, threshold) }
        if (last || x.size >= LIMIT) {
            if (!confirmed && found.size >= 8000) detect(found.data, minOf(found.size, 30 * RATE), 0.6, unsure = 0.4)
            step = steps.size
        }
        if (!listening) found.clear()
        return before != pack.file to lang
    }
    /** The audio heard so far will come again. */
    fun rewind() { found.clear(); searched = 0 }
    /** After a pause: until the language is sure, what comes next is listened to as from the start. */
    fun again() { rewind(); if (!confirmed) step = 0 }
    /** Back to what is loaded, when the detected language's pack has been removed meanwhile. */
    fun keep(pack: Entry, lang: String) { this.pack = pack; this.lang = lang; step = steps.size; emit(SpeechEvent.Language(lang, 0f)) }
    fun file(speech: Samples) {
        val n = minOf(speech.size, 30 * RATE)
        if (n < 8000) return
        for ((size, threshold) in listOf(n to 0.6) + steps.reversed().map { it.first * RATE to it.second })
            if (size <= n && detect(speech.data, size, threshold)) break
        if (!confirmed) detect(speech.data, n, 0.6, unsure = if (known) 0.4 else 0.1)
    }
    private fun detect(x: FloatArray, n: Int, threshold: Double, unsure: Double? = null): Boolean {
        val lid = listener!!.pointer
        val probs = Native.lidPredict(lid, x, n) ?: return false
        val ranked = probs.indices.sortedByDescending { probs[it] }
        fun code(i: Int) = Native.lidLanguage(lid, i) ?: "other"
        val sure = probs[ranked[0]] >= threshold && code(ranked[0]) != "other"
        if (!sure && unsure == null) return false
        // How likely the installed languages are together. A few seconds rarely make tinylid sure among all it knows, but
        // often among these.
        val among = probs.indices.filter { i -> installed.any { store.variant(it, code(i)) != null } }.sumOf { probs[it].toDouble() }
        for (i in ranked.take(5)) {
            val p = probs[i].toDouble()
            val heard = code(i)
            val best = sure && i == ranked[0]
            val home = store.models.firstOrNull { store.variant(it, heard) != null } ?: continue
            val here = installed.firstOrNull { it.file == home.file } ?: installed.firstOrNull { store.variant(it, heard) != null }
            val tag = here?.let { store.variant(it, heard) }
            if (here == null || tag == null) {
                if (best && missing != heard) { missing = heard; emit(SpeechEvent.MissingPack(heard, home.file)) }
                continue
            }
            if (!best && p < (unsure ?: 1.0) && (unsure == null || p < 0.1 || p < 0.6 * among)) return false
            if (confirmed && lang != tag && p < 0.8) return false
            pack = here; lang = tag; confirmed = best
            if (confirmed) store.save("language", tag)
            emit(SpeechEvent.Language(tag, p.toFloat()))
            return true
        }
        return false
    }
    companion object {
        /** Seconds of speech, and how sure tinylid has to be after them. */
        private val steps = listOf(1 to 0.85, 2 to 0.75, 5 to 0.6, 10 to 0.6, 20 to 0.6)
        const val LIMIT = 60 * RATE
        fun check(store: Store, lang: String) {
            if (store.installed.none { lang == "auto" || lang in it.langs }) throw SpeechException(Problem.NoPack)
        }
    }
}

/** 16 kHz audio in, events out, for as long as the recording lasts. One thread at a time. [check] throws to end a long push. */
internal class LiveDecoder(private val pool: ModelPool, lang: String, private val segment: Int = 15 * 60 * RATE, private val check: () -> Unit = {}, private val emit: Emit) {
    private val choice = LanguageChoice(pool, lang, emit)
    private var pack = choice.pack
    private var lang = choice.lang
    private var model: Handle
    private var session = 0L
    /** Frames heard in all, and where the session began. */
    private var frames = 0
    var offset = 0; private set
    /** Audio kept for language detection: a little before the first speech, and what followed. */
    private val kept = Samples()
    private var heard = false
    /** Audio since the last committed word, or the last seconds when nobody speaks: a new session starts from here. */
    private val recent = Samples()
    /** Words of finished sessions, and the committed ones of this session. */
    private val settled = ArrayList<Word>()
    private var words = ArrayList<Word>()
    /** When the last committed word ended and when the next, not yet committed, begins. */
    private var lastEnd: Double? = null
    private var nextStart: Double? = null
    init {
        model = try { pool.model(pack) } catch (e: Throwable) { choice.release(); throw e }
        try { begin() } catch (e: Throwable) { release(); throw e }
    }
    fun release() {
        if (session != 0L) Native.sessionFree(session)
        session = 0
        model.release(); choice.release()
    }
    /** A new session at [offset]. */
    private fun begin() {
        if (session != 0L) Native.sessionFree(session)
        session = 0
        words = ArrayList(); lastEnd = null; nextStart = null
        // The model at hand is used as long as it fits: its file may have been removed.
        if (choice.pack.file != pack.file) {
            val other = try { pool.model(choice.pack) } catch (_: IllegalStateException) { null }
            if (other != null) { model.release(); model = other } else choice.keep(pack, lang)
        }
        pack = choice.pack; lang = choice.lang
        check()
        session = Native.sessionNew(model.pointer, lang)
    }
    private fun handle(json: ByteArray?) {
        val t = offset.toDouble() / RATE
        for (e in events(json)) {
            val new = e.optJSONArray("words").words(t)
            when (e.getString("type")) {
                "partial" -> {
                    val open = e.optJSONArray("open").words(t)
                    val tail = e.optJSONArray("tail").words(t)
                    nextStart = (open.firstOrNull() ?: tail.firstOrNull())?.start
                    emit(SpeechEvent.Partial(open, tail))
                }
                "commit" -> {
                    words += new; nextStart = null
                    lastEnd = new.lastOrNull { !it.isBreak }?.end ?: lastEnd
                    emit(SpeechEvent.Commit(new))
                }
                "replace" -> { words = ArrayList(new); emit(SpeechEvent.Replace(settled + new)) }
            }
            heard = heard || nextStart != null || new.isNotEmpty()
        }
    }
    private fun feed(x: FloatArray, n: Int) {
        for (i in 0 until n step 4096) { check(); handle(Native.sessionPush(session, x, i, minOf(4096, n - i))) }
    }
    /** The words of this session are not true any more. */
    private fun forget() = emit(if (settled.isEmpty()) SpeechEvent.Reset else SpeechEvent.Replace(settled.toList()))
    private fun switchLanguage() {
        check()
        forget()
        offset = frames - kept.size
        begin()
        feed(kept.data, kept.size)
    }
    fun push(x: FloatArray) {
        frames += x.size
        recent.add(x)
        if (choice.listening) {
            kept.add(x)
            if (!heard && kept.size > 5 * RATE) kept.drop(kept.size - 3 * RATE)
        }
        if (heard && choice.listening && choice.hear(kept, last = false)) switchLanguage() else feed(x, x.size)
        if (!choice.listening) kept.clear()
        val since = lastEnd?.let { (it * RATE).toInt() } ?: offset
        val needed = frames - if (nextStart != null) since else maxOf(since, frames - 5 * RATE)
        if (recent.size > needed + RATE) recent.drop(recent.size - maxOf(0, needed))
        // The engine keeps a session's words to format them, so a long recording takes several.
        if (frames - offset >= segment) {
            if (!choice.listening) renew()
            else if (!heard) {
                // No transcript to finish. Keep the listener and replay a short lead-in for speech at the boundary.
                val n = minOf(kept.size, RATE)
                offset = frames - n
                begin()
                feed(kept.data.copyOfRange(kept.size - n, kept.size), n)
            }
        }
    }
    /** Ends the session after its last committed word, in a pause if one comes soon enough, and gives the next one all sound since then. */
    private fun renew() {
        // Speech gets its first text within a second or so: until then "nothing follows" may be wrong.
        val t = offset.toDouble() / RATE
        // An open sentence with no committed words would be replayed on every push.
        if (lastEnd == null && nextStart != null) return
        val end = lastEnd ?: t
        val next = nextStart ?: maxOf(end, frames.toDouble() / RATE - 1)
        val gap = next - end
        if (gap < 0.4 && (lastEnd == null || frames - offset < segment + segment / 3)) return
        // The last call formats the committed words. Those it adds are said again by the next session, which hears more of them.
        for (e in events(Native.sessionFinish(session))) if (e.getString("type") == "replace") {
            var left = words.count { !it.isBreak }
            val formatted = ArrayList<Word>()
            for (w in e.optJSONArray("words").words(t)) { if (left == 0) break; formatted += w; if (!w.isBreak) left-- }
            if (left == 0) { words = formatted; emit(SpeechEvent.Replace(settled + words)) }
        }
        val last = words.lastOrNull()
        if (gap >= 0.4 && last != null && last.text.lastOrNull()?.let { it in ".?!؟。？！।" } == true) {
            val pause = Word("\n\n", last.end, last.end, join = true)
            words += pause; emit(SpeechEvent.Commit(listOf(pause)))
        }
        val cut = pause((end * RATE).toInt(), (next * RATE).toInt())
        settled += words; offset = minOf(cut, frames)
        recent.drop(recent.size - (frames - offset))
        begin()
        feed(recent.data, recent.size)
    }
    /**
     * A moment in the first pause: a session that starts within a word may miss the whole sentence after it. Not the
     * deepest pause, for there may be words before it whose text is still to come.
     */
    private fun pause(from: Int, to: Int): Int {
        val first = frames - recent.size
        val a = maxOf(0, from - first)
        val b = minOf(recent.size, to - first)
        val energy = (a until b - 480 step 160).map { i -> var e = 0f; for (k in i until i + 480) e += recent.data[k] * recent.data[k]; e }
        val least = energy.minOrNull() ?: return first + a
        val start = energy.indexOfFirst { it <= 4 * least + 480e-7f }
        val length = energy.drop(start).takeWhile { it <= 4 * least + 480e-7f }.size
        return first + a + (start + minOf(length / 2, 20)) * 160 + 240
    }
    /** After an error: back to the last renewal. The audio from [offset] on has to be pushed again. */
    fun restart() {
        frames = offset; kept.clear(); recent.clear(); heard = false; choice.rewind()
        forget()
        begin()
    }
    /** The recording was paused here: all words so far are final, and what comes next is heard for itself. */
    fun settle() {
        finish()
        settled += words; offset = frames
        kept.clear(); recent.clear(); heard = false; choice.again()
        begin()
    }
    fun finish() {
        if (choice.listening && choice.hear(kept, last = true)) switchLanguage()
        check()
        handle(Native.sessionFinish(session))
    }
}

/** [read] gives the file's sound from the start, block by block, until its callback returns false. [duration] in seconds, or 0. */
internal fun transcribeFile(pool: ModelPool, lang: String, duration: Double, check: () -> Unit, emit: Emit, read: ((FloatArray) -> Boolean) -> Unit) {
    val choice = LanguageChoice(pool, lang, emit)
    var model: Handle? = null
    var file = 0L
    try {
        if (lang == "auto") {
            // Up to 30 s of speech, however late it starts.
            val speech = Samples()
            val window = Samples()
            read { x ->
                check()
                window.add(x)
                if (window.size >= LanguageChoice.LIMIT) { speech.add(choice.speech(window.data, 0, window.size)); window.clear() }
                speech.size < 30 * RATE
            }
            if (speech.size < 30 * RATE && window.size > 0) speech.add(choice.speech(window.data, 0, window.size))
            choice.file(speech)
        }
        model = pool.model(choice.pack)
        file = Native.fileNew(model.pointer, choice.lang)
        fun drain() {
            while (true) {
                check()
                emit(SpeechEvent.Commit(parsed(Native.fileNext(file) ?: return).words(0.0)))
                if (duration > 0) emit(SpeechEvent.Progress((Native.filePosition(file) / duration).toFloat().coerceIn(0f, 1f)))
            }
        }
        // Always in blocks of five seconds: the engine's text can depend on how the audio is cut, and the reader's blocks vary.
        val block = Samples()
        read { x ->
            check()
            block.add(x)
            while (block.size >= 80000) { Native.filePush(file, block.data, 80000); block.drop(80000); drain() }
            true
        }
        Native.filePush(file, block.data, block.size)
        Native.fileFinish(file)
        drain()
        emit(SpeechEvent.Progress(1f))
    } finally {
        if (file != 0L) Native.fileFree(file)
        model?.release(); choice.release()
    }
}
