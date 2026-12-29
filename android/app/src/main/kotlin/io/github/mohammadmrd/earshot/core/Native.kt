package io.github.mohammadmrd.earshot.core

/** src/main/native/jni.c. Handles are pointers: each is freed once by its owner (Models.kt, Decoder.kt). JSON is UTF-8. */
internal object Native {
    init { System.loadLibrary("earshot") }
    external fun pinToBigCores(): Int
    external fun load(asr: String, vad: String, para: ByteArray?, threads: Int): Long
    external fun free(model: Long)
    external fun sessionNew(model: Long, lang: String): Long
    external fun sessionPush(session: Long, x: FloatArray, from: Int, n: Int): ByteArray?
    external fun sessionFinish(session: Long): ByteArray?
    external fun sessionFree(session: Long)
    external fun fileNew(model: Long, lang: String): Long
    external fun filePush(file: Long, x: FloatArray, n: Int)
    external fun fileFinish(file: Long)
    external fun fileNext(file: Long): ByteArray?
    external fun filePosition(file: Long): Float
    external fun fileFree(file: Long)
    external fun lidLoad(model: ByteArray, vad: ByteArray): Long
    external fun lidFree(lid: Long)
    external fun lidLanguage(lid: Long, i: Int): String?
    external fun lidPredict(lid: Long, x: FloatArray, n: Int): FloatArray?
    external fun lidSpeech(lid: Long, x: FloatArray, from: Int, n: Int): FloatArray
}
