package io.github.mohammadmrd.earshot.ui

import io.github.mohammadmrd.earshot.core.Word
import java.time.LocalDate
import org.junit.Assert.assertEquals
import org.junit.Test

class TextTest {
    @Test fun lengthsInWords() =
        assertEquals(listOf("1 s", "35 s", "1 min", "33 min", "1 h", "1 h 2 min"), listOf(0.2, 35.4, 59.6, 1999.0, 3630.0, 3725.0).map(::length))
    /** Each pause stands before the first word after it, however the text came, and never in the text. */
    @Test fun pausesBetweenParagraphs() {
        val all = listOf("One", "two.", "\n\n", "Three", "four", "five").mapIndexed { i, t -> Word(t, i * 1.0, i + if (t[0] == '\n') 0.0 else 0.8, t[0] == '\n') }
        fun shown(pauses: List<Double>) = blocks(all, "en", pauses = pauses).map { b -> b.pauses to b.words.map { it.text } }
        assertEquals(listOf(emptyList<Double>() to listOf("One", "two."), emptyList<Double>() to listOf("Three", "four", "five")), shown(emptyList()))
        assertEquals(listOf(listOf(0.0) to listOf("One"), listOf(0.9) to listOf("two."), listOf(1.9, 2.5) to listOf("Three", "four"), listOf(5.0) to listOf("five")), shown(listOf(0.0, 0.9, 1.9, 2.5, 5.0, 5.9)))
        val pauses = listOf(0.9, 1.9, 2.5, 5.0, 5.9)
        val growing = Blocks()
        var words = Words()
        for (w in all) { words += listOf(w); val known = pauses.filter { it <= w.end + 0.2 }; assertEquals(blocks(words, "en", pauses = known), growing.of(words, "en", known)) }
        assertEquals("One two.\n\nThree four five", plain(all))
    }
    /** The app ended after a pause was over: the sound is longer than what was written down. */
    @Test fun soundBeyondThePauseIsNoticed() {
        val root = java.nio.file.Files.createTempDirectory("earshot").toFile()
        try {
            fun sound(name: String, seconds: Int) = "Recordings/$name/audio.wav".also { java.io.File(root, it).run { parentFile!!.mkdirs(); writeBytes(ByteArray(44 + seconds * 32000)) } }
            val said = Words(listOf(Word("Before", 0.0, 4.0)))
            val whole = Session(kind = Kind.Dictation, audio = sound("a", 5), seconds = 5.0, words = said)
            val longer = Session(kind = Kind.Dictation, audio = sound("b", 9), seconds = 5.0, words = said, pauses = listOf(2.0))
            assertEquals(listOf(whole, longer.copy(cut = true, seconds = 9.0, missing = 5.0, pauses = listOf(2.0, 5.0))), Transcripts(root).adopt(listOf(whole, longer), emptyList()))
            // One block of 500 samples after going on; and none, because a call held the microphone.
            fun after(more: Int, said: Int = 80_123) = Session(kind = Kind.Dictation, audio = "Recordings/$more/audio.wav", seconds = said / 16000.0).also { s -> java.io.File(root, s.audio!!).run { parentFile!!.mkdirs(); writeBytes(ByteArray(44 + 2 * (said + more))) } }
            assertEquals(listOf(true, true, false), Transcripts(root).adopt(listOf(after(500), after(1), after(0)), emptyList()).map { it.cut })
            // An older transcript without a length opens as it was.
            listOf(whole.copy(seconds = 0.0)).let { assertEquals(it, Transcripts(root).adopt(it, emptyList())) }
        } finally { root.deleteRecursively() }
    }
    @Test fun daysByName() {
        val today = LocalDate.of(2026, 1, 2) // A Friday.
        fun name(daysAgo: Long) = dayName(today.minusDays(daysAgo), today)
        assertEquals(listOf("Today", "Yesterday", "Wednesday", "Saturday", "Dec 26, 2025"), listOf(0L, 1, 2, 6, 7).map(::name))
        assertEquals("Mar 4", dayName(LocalDate.of(2026, 3, 4), LocalDate.of(2026, 6, 1)))
        // A clock that was set back must not turn a later day into a weekday.
        assertEquals("Jan 3", name(-1))
    }
}
