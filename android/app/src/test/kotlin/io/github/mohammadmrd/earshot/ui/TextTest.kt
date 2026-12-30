package io.github.mohammadmrd.earshot.ui

import java.time.LocalDate
import org.junit.Assert.assertEquals
import org.junit.Test

class TextTest {
    @Test fun daysByName() {
        val today = LocalDate.of(2026, 1, 2) // A Friday.
        fun name(daysAgo: Long) = dayName(today.minusDays(daysAgo), today)
        assertEquals(listOf("Today", "Yesterday", "Wednesday", "Saturday", "Dec 26, 2025"), listOf(0L, 1, 2, 6, 7).map(::name))
        assertEquals("Mar 4", dayName(LocalDate.of(2026, 3, 4), LocalDate.of(2026, 6, 1)))
        // A clock that was set back must not turn a later day into a weekday.
        assertEquals("Jan 3", name(-1))
    }
}
