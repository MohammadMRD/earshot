package io.github.mohammadmrd.earshot.core

import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * The recorded sound: a 16 kHz mono WAV, written as it arrives. One thread writes, another may read behind it. The
 * sizes in the header are brought up to date now and then; [repair] sets them right after a crash.
 */
internal class Track(val file: File) {
    private val disk = RandomAccessFile(file, "rw")
    private val channel = disk.channel
    private var synced = 0
    /** Frames so far, written or not. */
    var cursor = 0; private set
    /** Frames that can be read. */
    @Volatile var published = 0; private set
    @Volatile var ended = false; private set
    @Volatile var error: Exception? = null; private set
    init { try { writeHeader(disk, cursor) } catch (e: IOException) { disk.close(); throw e } }

    /** A full disk is not the end: the time stays empty, and writing goes on once there is room. */
    fun append(x: ShortArray, n: Int) {
        check(!ended && n in 0..LIMIT - cursor)
        val bytes = ByteBuffer.allocate(n * 2).order(ByteOrder.LITTLE_ENDIAN)
        bytes.asShortBuffer().put(x, 0, n)
        val at = cursor
        cursor += n
        write {
            var pos = HEADER + at * 2L
            while (bytes.hasRemaining()) pos += channel.write(bytes, pos)
            if (cursor - synced > 5 * RATE) { writeHeader(disk, cursor); disk.fd.sync(); synced = cursor }
        }
    }
    /** Silence up to [frame]. The file system fills it with zeros. */
    fun pad(frame: Int) {
        check(!ended && frame <= LIMIT)
        if (frame <= cursor) return
        cursor = frame
        write { disk.setLength(HEADER + frame * 2L) }
    }
    private fun write(body: () -> Unit) = try { body(); published = cursor; error = null } catch (e: IOException) { error = problem(e) }
    /** All of it, safely on the disk. */
    fun save() = write { if (disk.length() < HEADER + cursor * 2L) disk.setLength(HEADER + cursor * 2L); writeHeader(disk, cursor); disk.fd.sync(); synced = cursor }
    fun close() {
        if (ended) return
        save()
        ended = true
    }
    /** After the last read. */
    fun release() = disk.close()
    fun read(from: Int, n: Int): FloatArray {
        val bytes = ByteBuffer.allocate(n * 2).order(ByteOrder.LITTLE_ENDIAN)
        while (bytes.hasRemaining()) if (channel.read(bytes, HEADER + from * 2L + bytes.position()) < 0) throw IOException("Cannot read the recorded audio.")
        return FloatArray(n) { bytes.getShort(it * 2) / 32768f }
    }
    companion object {
        // Below the 32-bit RIFF size limit, with room for rounding and decoder lookahead.
        const val LIMIT = 37 * 3600 * RATE
        const val HEADER = 44
        private fun writeHeader(disk: RandomAccessFile, frames: Int) {
            val bytes = header(frames)
            while (bytes.hasRemaining()) disk.channel.write(bytes, bytes.position().toLong())
        }
        fun header(frames: Int): ByteBuffer {
            val b = ByteBuffer.allocate(HEADER).order(ByteOrder.LITTLE_ENDIAN)
            b.put("RIFF".toByteArray()).putInt(36 + frames * 2).put("WAVEfmt ".toByteArray())
            b.putInt(16).putShort(1).putShort(1).putInt(RATE).putInt(RATE * 2).putShort(2).putShort(16)
            b.put("data".toByteArray()).putInt(frames * 2)
            b.rewind()
            return b
        }
        /** False when there is no sound in it. */
        fun repair(file: File): Boolean {
            val count = (file.length() - HEADER) / 2
            if (count !in 1L..(0xffffffffL - 36) / 2) return false
            val frames = count.toInt()
            RandomAccessFile(file, "rw").use { writeHeader(it, frames); it.fd.sync() }
            return true
        }
    }
}
