package io.github.mohammadmrd.earshot.dictation

import io.github.mohammadmrd.earshot.core.Word
import io.github.mohammadmrd.earshot.ui.isBreak

/** [at]: where the selection starts in the whole text, or -1 if the app does not say. */
internal data class Around(val before: String, val selected: String, val after: Char?, val at: Int = -1)

/** The field being dictated into. It is looked up again at every step, because the user may type or leave. */
internal interface Spot {
    /** At least [count] characters before the cursor, if there are that many. Null: gone, private or unreadable. */
    fun around(count: Int): Around?
    /** Replaces the selection and [delete] characters before it, if the field is still as in [seen]. */
    fun write(delete: Int, text: String, seen: Around): Boolean
    /** All at once, for fields that cannot be read. */
    fun insert(text: String): Boolean
    /** The whole text is in the field. */
    fun done() {}
}

/**
 * Shows words at the cursor while they are spoken, and corrects them there. It only ever removes text that it wrote
 * and has just found again at the same place. When the user types or moves the cursor, the words so far stay as they
 * are, and the next ones follow at the new place once the typing pauses.
 */
internal class LiveText(private val spot: Spot, private val now: () -> Long, val format: (List<Word>) -> String) {
    private var begun: Around? = null
    private var tried = false          // something was written, or at least sent
    private var written = ""           // with [lead]
    private var lead = ""
    private var start = -1             // where it begins
    private var last = 0               // characters sent with the last change
    private var sure = false           // and found in the field since
    private var end = 0.0              // of its last word, in seconds
    private var left = 0.0             // words spoken before this stay at earlier places
    private var original = ""          // the selection it replaced, while that can be put back
    /** The same, but never forgotten. */
    var replaced = ""; private set
    private var place = ""             // what stood before it
    private var lost = false           // the field took only a part, or changed it
    private var slow = false
    private var seen: Around? = null
    private var since = 0L

    /** Before the first word. False: the field cannot be read yet, so nothing can be shown before the end. */
    fun begin(): Boolean { begun = spot.around(CHECK); return readable }
    val readable get() = begun != null
    val active get() = tried

    private fun holds(a: Around, n: Int) = a.selected.isEmpty() && a.before.endsWith(written.takeLast(n)) &&
        (a.at < 0 || start < 0 || a.at == start + written.length)
    /** Null also after a slow answer: it would hold up the Stop button, and the user may have typed since. */
    private fun read(count: Int): Around? {
        val asked = now()
        val a = spot.around(count)
        if (now() - asked > SLOW) { slow = true; return null }
        return a
    }
    /** Still the same place: our words, or what was there before them, are right before the cursor. */
    fun here(): Boolean {
        val n = maxOf(CHECK, last + 8)
        val a = spot.around(n) ?: return false
        return if (written.isEmpty()) !tried && a == begun else holds(a, n)
    }
    /** After the last [show]: nothing is missing from the field. */
    fun settled() = tried && !lost && (written.isEmpty() || here())

    /** False: the text could not be placed. */
    fun show(words: List<Word>, final: Boolean = false): Boolean {
        if (!final && (!readable || slow)) return false
        // The first look failed, but the field answers now. What is selected in it may have been selected since.
        if (!readable) begun = read(CHECK)?.takeIf { it.selected.isEmpty() } ?: return false
        var rest = rest(words)
        var text = format(rest)
        if (!final && (text.isEmpty() || sure && seen == null && written.trimEnd() == lead + text)) return true
        val need = maxOf(CHECK, last + 8, written.length - common(written, lead + text) + 8)
        val a = read(need) ?: return false
        if (!tried) {
            // Replaces what was selected when the dictation began, never something selected since.
            if (a.selected.isNotEmpty() && (a.selected != begun!!.selected || a.at != begun!!.at)) return false
            original = a.selected; replaced = original; place = a.before.takeLast(CHECK); start = a.at
        } else if (written.isNotEmpty() && holds(a, need)) { sure = true; seen = null }
        else {
            if (a != seen) { seen = a; since = now() }
            if (!final && now() - since < PAUSE) return true
            if (a.selected.isNotEmpty()) return false
            if (written.isNotEmpty()) {
                if (!sure && !(read(4 * need) ?: return false).before.contains(written.takeLast(maxOf(CHECK, last)))) lost = true
                left = end
            }
            written = ""; original = ""; start = a.at; last = 0
            lead = if (a.before.lastOrNull()?.isWhitespace() == false) " " else ""
            rest = rest(words); text = format(rest)
            if (text.isEmpty()) return true
        }
        if (text.isEmpty()) return written.isEmpty() || replace(original, a)
        if (!replace(lead + if (final || a.after != null) text.atCursor(a.after) else text, a)) return false
        end = rest.last { !it.isBreak }.end
        return true
    }

    /** Takes back what it wrote and restores the selection. False: it could not. */
    fun undo(): Boolean {
        if (written.isEmpty()) return true
        val a = read(written.length) ?: return false
        return holds(a, written.length) && replace(original, a)
    }
    /** What was replaced is seen to stand at its old place again. */
    fun restored(): Boolean {
        if (replaced.isEmpty()) return true
        val n = CHECK + replaced.length
        val a = spot.around(n) ?: return false
        return (a.before + a.selected).takeLast(n) == place + replaced && (a.at < 0 || start < 0 || a.at + a.selected.length == start + replaced.length)
    }

    private fun replace(next: String, a: Around): Boolean {
        if (next == written) return true
        val same = common(written, next)
        tried = true
        if (!spot.write(written.length - same, next.substring(same), a)) return false
        last = next.length - same
        written = next; sure = false
        return true
    }
    /** What both begin with, without cutting a letter from its accents or an emoji in two. */
    private fun common(a: String, b: String): Int {
        var n = a.commonPrefixWith(b).length
        while (n > 0 && (a.getOrNull(n).joins() || b.getOrNull(n).joins() || a[n - 1] == JOINER)) n--
        return n
    }
    private fun Char?.joins() = this != null && (isLowSurrogate() || this == JOINER ||
        category in setOf(CharCategory.NON_SPACING_MARK, CharCategory.ENCLOSING_MARK, CharCategory.COMBINING_SPACING_MARK))

    /** By time, because a later guess may split the same sound into other words. */
    private fun rest(words: List<Word>) =
        if (left == 0.0) words else words.dropWhile { it.isBreak || (it.start + it.end) / 2 <= left }

    companion object {
        const val CHECK = 32
        const val PAUSE = 1500L
        const val SLOW = 500L
        const val JOINER = '\u200d'
    }
}
