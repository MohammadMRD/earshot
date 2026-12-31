package io.github.mohammadmrd.earshot.dictation

import io.github.mohammadmrd.earshot.core.Word
import io.github.mohammadmrd.earshot.ui.plain
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class LiveTextTest {
    private class Field(var text: String, var from: Int = text.length, var to: Int = from) : Spot {
        var knows = true; var readable = true; var takes = true; var limit = Int.MAX_VALUE; var deleted = 0
        var late = {}  // happens between looking at the text and the answer
        override fun around(count: Int) = if (!readable) null else
            Around(text.substring(maxOf(0, from - count), from), text.substring(from, to), text.getOrNull(to), if (knows) from else -1).also { late() }
        override fun write(delete: Int, text: String, seen: Around): Boolean {
            if (!takes) return true
            deleted += delete
            val next = this.text.replaceRange(from - delete, to, text)
            if (next.length > limit) return true
            this.text = next
            from = from - delete + text.length; to = from
            return true
        }
        override fun insert(text: String) = write(0, text, Around("", "", null))
        fun type(s: String) { insert(s) }
    }
    private var time = 0L
    private fun live(f: Field) = LiveText(f, { time }, ::plain).also { it.begin() }
    /** One letter is a tenth of a second. */
    private fun w(s: String): List<Word> { var t = 0.0; return s.split(" ").map { val from = t; t += it.length / 10.0; Word(it, from, t) } }

    @Test fun corrects() {
        val f = Field("Hi !", 3); val l = live(f)
        l.show(w("meat me")); assertEquals("Hi meat me!", f.text)
        l.show(w("meat me by")); assertEquals(0, f.deleted)
        l.show(w("Meet me")); assertEquals("Hi Meet me!", f.text)
        l.show(emptyList()); assertEquals("Hi Meet me!", f.text)
        assertTrue(l.show(w("Meet me"), true)); assertTrue(l.settled())
        l.undo(); assertEquals("Hi !", f.text)
    }
    @Test fun restoresSelection() {
        val f = Field("one two three", 4, 7); val l = live(f)
        l.show(w("2")); assertEquals("one 2 three", f.text)
        assertTrue(l.undo()); assertEquals("one two three", f.text); assertTrue(l.restored())
    }
    @Test fun knowsWhenTheSelectionIsNotBack() {
        fun after(knows: Boolean = true, change: (Field, LiveText) -> Unit) {
            val f = Field("one two three", 4, 7); f.knows = knows; val l = live(f)
            l.show(w("2")); change(f, l); assertEquals("two", l.replaced)
        }
        after { f, l -> f.late = { time += 600 }; assertFalse(l.undo()); assertEquals("one 2 three", f.text); assertFalse(l.restored()) }
        after { f, l -> f.readable = false; assertFalse(l.undo()); assertFalse(l.restored()) }
        after { f, l -> f.takes = false; assertTrue(l.undo()); assertFalse(l.restored()) }
        after { f, l -> f.type("x"); l.show(w("2 3")); time += 2000; l.show(w("2 3")); l.undo(); assertEquals("one 2x three", f.text); assertFalse(l.restored()) }
        after(knows = false) { f, l -> assertFalse(l.restored()); l.undo(); assertTrue(l.restored()) }
        // Not even written: the selection is still there.
        val f = Field("one two three", 4, 7); val l = LiveText(object : Spot by f { override fun write(delete: Int, text: String, seen: Around) = false }, { time }, ::plain)
        l.begin(); l.show(w("2")); assertTrue(l.undo()); assertTrue(l.restored())
    }
    @Test fun neverSplitsLetters() {
        val f = Field(""); val l = live(f)
        l.show(w("a\uD83D\uDE00")); l.show(w("a\uD83D\uDE01")); assertEquals("a\uD83D\uDE01", f.text); assertEquals(2, f.deleted)
        l.show(w("\uD83D\uDC69\u200D\uD83D\uDCBB")); f.deleted = 0; l.show(w("\uD83D\uDC69\u200D\uD83D\uDD2C")); assertEquals(5, f.deleted)
        l.show(w("كَ")); f.deleted = 0; l.show(w("كُ")); assertEquals("كُ", f.text); assertEquals(2, f.deleted)
    }
    @Test fun leavesTypingAlone() {
        val f = Field(""); val l = live(f)
        l.show(w("one two")); f.type("x")
        l.show(w("ONE TWO three")); assertEquals("one twox", f.text)
        time += 1000; f.type("y"); l.show(w("one two three")); assertEquals("one twoxy", f.text)
        time += 1000; l.show(w("one two three")); assertEquals("one twoxy", f.text)
        time += 600; l.show(w("one two three")); assertEquals("one twoxy three", f.text)
        l.show(w("one two tree house")); assertEquals("one twoxy tree house", f.text)
        f.to = f.text.length; f.from = 0  // the user selects everything
        time += 5000; l.show(w("one two tree house now")); assertEquals("one twoxy tree house", f.text)
        assertFalse(l.show(w("one two tree house now"), true)); assertEquals("one twoxy tree house", f.text)
    }
    @Test fun ignoresLateAnswers() {
        val f = Field(""); val l = live(f)
        l.show(w("one two")); f.type("x"); l.show(w("one two three"))
        // The app hangs: more typing waits behind the question, and the answer is as old as the wait.
        time += 250; f.late = { time += 1600; f.type("y") }
        l.show(w("one two three")); assertEquals("one twoxy", f.text)
        f.late = {}
        assertTrue(l.show(w("one two three"), true)); assertEquals("one twoxy three ", f.text)
        val g = Field(""); val m = live(g)
        m.show(w("ton")); g.late = { time += 600; g.type("x") }
        m.show(w("tan")); assertEquals("tonx", g.text)
        // The same for the last look, and for taking everything back.
        for (last in listOf<(LiveText) -> Unit>({ assertFalse(it.show(w("tan"), true)) }, { it.undo() })) {
            val h = Field(""); val n = live(h)
            n.show(w("ton")); h.late = { time += 600; h.type("x") }
            last(n); assertEquals("tonx", h.text)
        }
        // The second look, when the first was quick.
        val h = Field("ab"); val n = live(h)
        n.show(w("ton")); h.type("x")
        var looks = 0; h.late = { if (++looks == 2) { time += 600; h.from = 0 } }
        assertFalse(n.show(w("ton tan"), true)); assertEquals("abtonx", h.text)
    }
    @Test fun endsWhileTyping() {
        val f = Field(""); val l = live(f)
        l.show(w("one two")); l.show(w("one two")); f.type("x")
        assertTrue(l.show(w("one two"), true)); assertTrue(l.settled()); assertEquals("one twox", f.text)
    }
    @Test fun noticesFieldsThatDoNotTakeIt() {
        val dead = Field("a"); dead.takes = false; var l = live(dead)
        l.show(w("one")); l.show(w("one two")); assertTrue(l.active)
        time += 2000; l.show(w("one two")); l.show(w("one two"), true); assertFalse(l.settled())
        val blind = Field("a"); blind.readable = false; l = live(blind)
        assertFalse(l.show(w("one"), true)); assertFalse(l.readable); assertEquals("a", blind.text)
        val short = Field(""); short.limit = 5; l = live(short)
        l.show(w("one")); l.show(w("one two three")); l.show(w("one two three"), true); assertFalse(l.settled())
    }
    @Test fun firstLookMayFail() {
        val f = Field("a !", 2); f.readable = false; val l = live(f)
        assertFalse(l.show(w("one"))); f.readable = true
        assertTrue(l.show(w("one two"), true)); assertTrue(l.settled()); assertEquals("a one two!", f.text)
        // Nobody knows whether this was selected before or since.
        val g = Field("one two", 4, 7); g.readable = false; val m = live(g); g.readable = true
        assertFalse(m.show(w("three"), true)); assertFalse(m.readable); assertEquals("one two", g.text)
    }
    @Test fun knowsItsOwnWord() {
        val f = Field("go "); val l = live(f)
        l.show(w("go")); assertEquals("go go", f.text)
        f.from = 2; f.to = 2  // right after the user's own word
        l.undo(); l.show(w("no")); assertEquals("go go", f.text)
        time += 5000; l.show(w("no")); l.show(w("no"), true); assertEquals("go go", f.text)
    }
    @Test fun leavesLaterSelectionAlone() {
        val f = Field("keep this", 9); val l = live(f)
        f.from = 0; f.to = 4
        assertFalse(l.show(w("one"))); assertFalse(l.show(w("one"), true)); assertEquals("keep this", f.text)
        f.from = 9; f.to = 9; l.show(w("one")); assertEquals("keep thisone", f.text)
    }
    @Test fun splitsWordsDifferently() {
        val f = Field(""); val l = live(f)
        l.show(w("ice cream")); l.show(w("ice cream")); f.type("X")
        assertTrue(l.show(w("icecream now"), true)); assertEquals("ice creamX now ", f.text)
        val g = Field(""); val m = live(g)
        m.show(w("icecream")); g.type("X"); m.show(w("ice cream now"), true); assertEquals("icecreamX now ", g.text)
    }
    @Test fun appSaysNoPositions() {
        val f = Field("a "); f.knows = false; val l = live(f)
        l.show(w("one")); l.show(w("two three")); assertEquals("a two three", f.text)
    }
    @Test fun followsRestarts() {
        val f = Field("a"); val l = live(f)
        assertTrue(l.here()); f.type("b"); assertFalse(l.here())
        l.show(w("one")); assertTrue(l.here()); f.type("c"); assertFalse(l.here())
    }
    @Test fun longText() {
        val f = Field(""); val l = live(f); val all = List(2000) { "word$it" }
        for (n in 1..2000 step 40) l.show(w(all.take(n).joinToString(" ")))
        l.show(w(all.joinToString(" ")), true); assertEquals(all.joinToString(" ") + " ", f.text)
    }
}
