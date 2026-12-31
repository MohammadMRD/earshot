package io.github.mohammadmrd.earshot.core

import android.net.Uri
import java.io.File
import java.util.UUID
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.StateFlow

/** The engine's word. [join]: no space before it. Text may also be "\n" or "\n\n" (with join) at paragraph breaks. */
data class Word(val text: String, val start: Double, val end: Double, val join: Boolean = false)

data class Pack(val file: String, val name: String, val langs: List<String>, val bytes: Long, val installed: Boolean)

sealed interface SpeechEvent {
    /** The microphone really delivers sound: show "Recording" only now. Again after each pause. */
    data object Started : SpeechEvent
    data class Partial(val open: List<Word>, val tail: List<Word>) : SpeechEvent
    data class Commit(val words: List<Word>) : SpeechEvent
    /** Replaces all committed words of this session. */
    data class Replace(val words: List<Word>) : SpeechEvent
    data object Reset : SpeechEvent
    /** Once for every pause, after so many seconds of recording: no more words from before it come. [whole]: none is missing. */
    data class Paused(val at: Double, val whole: Boolean = true) : SpeechEvent
    data class Language(val lang: String, val probability: Float?) : SpeechEvent
    data class MissingPack(val lang: String, val file: String) : SpeechEvent
    /** Plain RMS, 0..1, about 30 times a second. */
    data class Level(val rms: Float) : SpeechEvent
    data class Progress(val done: Float) : SpeechEvent
    /** Seconds of audio without text yet; 0 when caught up. If the last one before the end is above 0, the text is incomplete. */
    data class Behind(val seconds: Double) : SpeechEvent
    /** The recording goes on, but the user should know. */
    data class Warning(val message: String) : SpeechEvent
}

enum class Problem { Offline, Http, Integrity, DiskFull, NoPack, MicDenied, MicMissing, MicBusy, Decode, Engine }
class SpeechException(val problem: Problem, message: String? = null, cause: Throwable? = null) : Exception(message ?: problem.name, cause)

interface Recording {
    val id: UUID
    /** Every event of this recording, from the first; ends after stop() or cancel(). For one collector. */
    val events: Flow<SpeechEvent>
    /** Lets the microphone go, with the sound so far safe on the disk. Returns the seconds recorded. */
    suspend fun pause(): Double
    /** Goes on in the same audio, and returns when sound arrives. If it fails, the recording is still paused. */
    suspend fun resume()
    /** Ends capture, transcribes what is left, and returns the audio (16 kHz mono WAV). Safe to call twice. */
    suspend fun stop(): File
    /** Ends capture at once and deletes the audio. Works from the moment record() is called. */
    fun cancel()
}

/** One instance per process, shared by the app, the keyboard and the floating button. [lang]: an exact code, or "auto". */
interface SpeechCore {
    val packs: StateFlow<List<Pack>>
    fun suggestedPack(): String
    /** Cancel the coroutine to stop the download. */
    suspend fun install(file: String, progress: (done: Long, total: Long) -> Unit)
    suspend fun remove(file: String)
    /** The caller holds the RECORD_AUDIO permission and, outside a visible activity or keyboard, a microphone foreground service. */
    suspend fun record(lang: String): Recording
    /** As [record], for text that goes into another app: the audio is never offered again, and is gone when stop() returns. */
    suspend fun dictate(lang: String): Recording = record(lang)
    fun transcribe(source: Uri, lang: String): Flow<SpeechEvent>
    /** Every recording on disk that is not being made now, ready to be read. The caller knows which of them have a transcript. */
    suspend fun unfinished(): List<File>
}
