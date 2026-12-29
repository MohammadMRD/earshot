package io.github.mohammadmrd.earshot.core

import android.content.Context
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import java.nio.Buffer
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.sin

/** Windowed-sinc conversion to 16 kHz, block by block. */
internal class Resampler(val rate: Int) {
    private val step = rate.toDouble() / RATE
    private val half: Int
    private val table: Array<FloatArray>
    private val buffer = Samples()
    private var pos: Double
    init {
        val cut = minOf(1.0, RATE.toDouble() / rate) * 0.95
        half = ceil(8 / cut).toInt()
        table = Array(PHASES) { p ->
            val row = DoubleArray(2 * half) { k ->
                val x = k - half + 1 - p.toDouble() / PHASES
                val a = PI * x * cut
                val window = cos(PI * x / (2 * half))
                (if (abs(a) < 1e-9) 1.0 else sin(a) / a) * window * window
            }
            val sum = row.sum()
            FloatArray(row.size) { (row[it] / sum).toFloat() }
        }
        buffer.add(FloatArray(half - 1))
        pos = (half - 1).toDouble()
    }
    fun run(x: FloatArray): FloatArray {
        if (rate == RATE) return x
        buffer.add(x)
        val out = Samples()
        val one = FloatArray(1)
        while (pos.toInt() + half < buffer.size) {
            val i = pos.toInt()
            val row = table[((pos - i) * PHASES).toInt()]
            var y = 0f
            for (k in row.indices) y += buffer.data[i - half + 1 + k] * row[k]
            one[0] = y; out.add(one)
            pos += step
        }
        val used = (pos.toInt() - half + 1).coerceIn(0, buffer.size)
        buffer.drop(used); pos -= used
        return out.data.copyOf(out.size)
    }
    /** What is still inside, at the end of the sound. */
    fun end() = if (rate == RATE) FloatArray(0) else run(FloatArray(half))
    private companion object { const val PHASES = 256 }
}

/** Interleaved PCM of any common encoding to mono. */
internal fun mono(bytes: ByteBuffer, encoding: Int, channels: Int): FloatArray {
    val b = bytes.order(ByteOrder.LITTLE_ENDIAN)
    val at = b.position()
    val width = when (encoding) {
        AudioFormat.ENCODING_PCM_8BIT -> 1
        AudioFormat.ENCODING_PCM_16BIT -> 2
        ENCODING_24 -> 3
        AudioFormat.ENCODING_PCM_FLOAT, ENCODING_32 -> 4
        else -> throw SpeechException(Problem.Decode)
    }
    return FloatArray(b.remaining() / (width * channels)) { f ->
        var sum = 0f
        for (c in 0 until channels) {
            val i = at + (f * channels + c) * width
            sum += when (encoding) {
                AudioFormat.ENCODING_PCM_8BIT -> ((b.get(i).toInt() and 255) - 128) / 128f
                AudioFormat.ENCODING_PCM_16BIT -> b.getShort(i) / 32768f
                ENCODING_24 -> ((b.get(i).toInt() and 255) or ((b.get(i + 1).toInt() and 255) shl 8) or (b.get(i + 2).toInt() shl 16)) / 8388608f
                ENCODING_32 -> b.getInt(i) / 2147483648f
                else -> b.getFloat(i)
            }
        }
        sum / channels
    }
}
// AudioFormat has names for these only from API 31 on.
private const val ENCODING_24 = 21
private const val ENCODING_32 = 22

/** The first audio track of a sound or video file. */
internal class Media(private val context: Context, private val source: Uri) {
    private fun <T> open(body: (MediaExtractor, MediaFormat, String) -> T): T {
        if (source.scheme != "content" && source.scheme != "file") throw SpeechException(Problem.Decode)
        val extractor = MediaExtractor()
        try {
            val asset = context.contentResolver.openAssetFileDescriptor(source, "r") ?: throw SpeechException(Problem.Decode)
            asset.use {
                if (it.declaredLength < 0) extractor.setDataSource(it.fileDescriptor)
                else extractor.setDataSource(it.fileDescriptor, it.startOffset, it.declaredLength)
            }
            for (i in 0 until extractor.trackCount) {
                val format = extractor.getTrackFormat(i)
                val mime = format.getString(MediaFormat.KEY_MIME) ?: continue
                if (mime.startsWith("audio/")) { extractor.selectTrack(i); return body(extractor, format, mime) }
            }
            throw SpeechException(Problem.Decode)
        } catch (e: SpeechException) { throw e
        } catch (e: java.io.IOException) { throw SpeechException(Problem.Decode, cause = e)
        } catch (e: SecurityException) { throw SpeechException(Problem.Decode, cause = e)
        } finally { extractor.release() }
    }
    val duration: Double by lazy { open { _, f, _ -> if (f.containsKey(MediaFormat.KEY_DURATION)) f.getLong(MediaFormat.KEY_DURATION) / 1e6 else 0.0 } }

    /** 16 kHz mono blocks until the end, or until [body] returns false. */
    fun read(check: () -> Unit, body: (FloatArray) -> Boolean) = open { extractor, format, mime ->
        val codec = try { MediaCodec.createDecoderByType(mime) } catch (e: Exception) { throw SpeechException(Problem.Decode, cause = e) }
        try {
            codec.configure(format, null, null, 0)
            codec.start()
            decode(extractor, codec, format, check, body)
        } catch (e: MediaCodec.CodecException) { throw SpeechException(Problem.Decode, cause = e)
        } finally { codec.release() }
    }
    private fun decode(extractor: MediaExtractor, codec: MediaCodec, input: MediaFormat, check: () -> Unit, body: (FloatArray) -> Boolean) {
        var format = input
        var resampler: Resampler? = null
        val info = MediaCodec.BufferInfo()
        var fed = false
        var idle = System.nanoTime()
        while (true) {
            check()
            if (!fed) {
                val i = codec.dequeueInputBuffer(0)
                if (i >= 0) {
                    val n = extractor.readSampleData(codec.getInputBuffer(i)!!, 0)
                    fed = n < 0
                    if (fed) codec.queueInputBuffer(i, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                    else { codec.queueInputBuffer(i, 0, n, extractor.sampleTime, 0); extractor.advance() }
                    idle = System.nanoTime()
                }
            }
            val o = codec.dequeueOutputBuffer(info, 10_000)
            if (o == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) format = codec.outputFormat
            // A broken decoder may never answer.
            if (o < 0) { if (System.nanoTime() - idle > 30_000_000_000) throw SpeechException(Problem.Decode); continue }
            var more = true
            if (info.size > 0) {
                val bytes = codec.getOutputBuffer(o)!!
                // As Buffer: ByteBuffer has its own versions of these only on newer phones.
                (bytes as Buffer).position(info.offset); (bytes as Buffer).limit(info.offset + info.size)
                val encoding = if (format.containsKey(MediaFormat.KEY_PCM_ENCODING)) format.getInteger(MediaFormat.KEY_PCM_ENCODING) else AudioFormat.ENCODING_PCM_16BIT
                val rate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                val x = mono(bytes, encoding, format.getInteger(MediaFormat.KEY_CHANNEL_COUNT))
                val old = resampler
                if (old != null && old.rate != rate) more = body(old.end())
                val now = if (old?.rate == rate) old else Resampler(rate).also { resampler = it }
                more = more && body(now.run(x))
            }
            codec.releaseOutputBuffer(o, false)
            idle = System.nanoTime()
            if (!more) return
            if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) { resampler?.let { body(it.end()) }; return }
        }
    }
}
