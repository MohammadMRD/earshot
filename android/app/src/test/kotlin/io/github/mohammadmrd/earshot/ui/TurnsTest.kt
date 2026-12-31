package io.github.mohammadmrd.earshot.ui

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import kotlinx.coroutines.yield
import org.junit.Assert.assertEquals
import org.junit.Test

/** The order of pausing and going on, with every step held until the test lets it end. */
class TurnsTest {
    private val taken = ArrayList<Boolean>()
    private var gate = CompletableDeferred<Boolean>()
    private fun test(body: suspend (Turns) -> Unit) = runBlocking { body(Turns(this) { taken += it; withContext(NonCancellable) { gate.await() } }) }
    /** Ends the step under way. */
    private suspend fun end(done: Boolean = true) { gate.also { gate = CompletableDeferred() }.complete(done); repeat(5) { yield() } }

    @Test fun lastPressWinsWhilePausing() = test { t ->
        t.want(false); t.want(true); t.want(false); end()
        assertEquals(listOf(false), taken) // The microphone stays closed.
        t.want(true); t.want(false); t.want(true); end()
        assertEquals(listOf(false, true), taken)
    }
    @Test fun goingOnWaitsForThePause() = test { t ->
        t.want(false); t.want(true); yield()
        assertEquals(listOf(false), taken)
        end(); assertEquals(listOf(false, true), taken)
        t.want(false); end(); assertEquals(listOf(false, true, false), taken)
        end()
    }
    @Test fun failedStepIsNotRepeated() = test { t ->
        t.want(false); end()
        t.want(true); end(false); assertEquals(listOf(false, true), taken)
        t.want(false); assertEquals(listOf(false, true), taken) // It is paused.
        t.want(true); end(); assertEquals(listOf(false, true, true), taken)
    }
    @Test fun onlyTheSecondTapOnPauseIsNotFinish() = test { t ->
        t.tapPause(1000); assertEquals(false, t.tapFinish(1100)); assertEquals(true, t.tapFinish(1200))
        // Resume was wanted in between, while the microphone still closes.
        t.tapPause(2000); t.want(true); assertEquals(true, t.tapFinish(2100))
        t.end(); end(); assertEquals(listOf(false), taken)
        t.tapPause(3000); assertEquals(true, t.tapFinish(3501))
        t.want(false); assertEquals(true, t.tapFinish(3502)) // Paused from the notification.
        end()
    }
    @Test fun finishCutsIn() = test { t ->
        t.want(false); t.want(true); t.end(); end()
        assertEquals(listOf(false), taken)
        t.want(false); end(); assertEquals(listOf(false, false), taken) // The next recording.
    }
}
