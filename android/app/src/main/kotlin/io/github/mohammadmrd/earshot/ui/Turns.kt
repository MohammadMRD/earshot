package io.github.mohammadmrd.earshot.ui

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch

/**
 * Pauses a recording and lets it go on. Every press only says what is wanted, and the last one wins. [take] goes one way
 * to its end before the next begins: true to record, false to pause. It returns false when it stays as it was. For one thread.
 */
internal class Turns(private val scope: CoroutineScope, private val take: suspend (Boolean) -> Boolean) {
    private var wanted = true
    private var now = true
    private var job: Job? = null
    private var tapped: Long? = null // Pause, on the key that is Finish after it.
    fun want(recording: Boolean) {
        tapped = null
        wanted = recording
        if (job?.isActive == true) return
        job = scope.launch(start = CoroutineStart.UNDISPATCHED) {
            while (now != wanted) {
                val to = wanted
                val done = take(to)
                ensureActive() // Finished meanwhile.
                if (done) now = to else wanted = now
            }
        }
    }
    fun tapPause(at: Long) { want(false); tapped = at }
    /** False for the second tap of a double tap on Pause, in milliseconds. After any other press Finish counts at once. */
    fun tapFinish(at: Long): Boolean = tapped.let { tapped = null; it == null || at - it > 500 }
    /** The recording is finished, whatever was going on. The next one begins as recording. */
    fun end() { job?.cancel(); job = null; tapped = null; wanted = true; now = true }
}
