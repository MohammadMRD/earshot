// Thin bridge between core/Native.kt and the engine's C API. Text crosses as UTF-8 bytes: JNI strings are not real UTF-8.
#define _GNU_SOURCE
#include <jni.h>
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "tinyasr.h"
#include "tinylid.h"

#define FN(ret, name, ...) JNIEXPORT ret JNICALL Java_io_github_mohammadmrd_earshot_core_Native_##name(JNIEnv *env, jobject self __attribute__((unused)), ##__VA_ARGS__)
#define PTR(type, h) ((type *)(intptr_t)(h))

static void fail(JNIEnv *env, const char *why) {
    if ((*env)->ExceptionCheck(env)) return;
    (*env)->ThrowNew(env, (*env)->FindClass(env, "java/lang/IllegalStateException"), why[0] ? why : "The recognizer failed.");
}
static jbyteArray text(JNIEnv *env, const char *s) {
    if (s == NULL) return NULL;
    jsize n = (jsize)strlen(s);
    jbyteArray out = (*env)->NewByteArray(env, n);
    if (out != NULL) (*env)->SetByteArrayRegion(env, out, 0, n, (const jbyte *)s);
    return out;
}
/// A copy of n samples; NULL with an exception pending when the range or the memory is not there.
static float *samples(JNIEnv *env, jfloatArray x, jint from, jint n) {
    float *p = malloc((n > 0 ? (size_t)n : 1) * sizeof(float));
    if (p == NULL) { fail(env, "Out of memory"); return NULL; }
    (*env)->GetFloatArrayRegion(env, x, from, n, p);
    if ((*env)->ExceptionCheck(env)) { free(p); return NULL; }
    return p;
}

/// From tinyasr.h: puts the calling thread on the fastest cores. How many there are, or 0 when unknown.
FN(jint, pinToBigCores) {
    (void)env;
    int cap[CPU_SETSIZE], n = 0, max = 0, big = 0;
    for (; n < CPU_SETSIZE; n++) {
        char path[64];
        snprintf(path, sizeof path, "/sys/devices/system/cpu/cpu%d/cpu_capacity", n);
        FILE *f = fopen(path, "r");
        if (f == NULL) break;
        if (fscanf(f, "%d", &cap[n]) != 1) cap[n] = 0;
        fclose(f);
        if (cap[n] > max) max = cap[n];
    }
    cpu_set_t set;
    CPU_ZERO(&set);
    for (int i = 0; i < n; i++) if (max > 0 && cap[i] * 10 >= max * 9) { CPU_SET(i, &set); big++; }
    return big > 0 && sched_setaffinity(0, sizeof set, &set) == 0 ? big : 0;
}

FN(jlong, load, jstring asr, jstring vad, jbyteArray para, jint threads) {
    char err[512] = "";
    const char *a = (*env)->GetStringUTFChars(env, asr, NULL), *v = a ? (*env)->GetStringUTFChars(env, vad, NULL) : NULL;
    tinyasr_models *m = a && v ? tinyasr_load_file(a, v, err, sizeof err) : NULL;
    if (v) (*env)->ReleaseStringUTFChars(env, vad, v);
    if (a) (*env)->ReleaseStringUTFChars(env, asr, a);
    if (m == NULL) { fail(env, err); return 0; }
    tinyasr_set_threads(m, (uint32_t)threads);
    jbyte *p = para ? (*env)->GetByteArrayElements(env, para, NULL) : NULL;
    if (para && !p) { tinyasr_free(m); return 0; }
    if (p) {
        // Optional: without it there are no paragraph breaks.
        tinyasr_set_para(m, (const uint8_t *)p, (size_t)(*env)->GetArrayLength(env, para), err, sizeof err);
        (*env)->ReleaseByteArrayElements(env, para, p, JNI_ABORT);
    }
    return (jlong)(intptr_t)m;
}
FN(void, free, jlong m) { (void)env; tinyasr_free(PTR(tinyasr_models, m)); }

FN(jlong, sessionNew, jlong m, jstring lang) {
    char err[512] = "";
    const char *l = (*env)->GetStringUTFChars(env, lang, NULL);
    if (l == NULL) return 0;
    tinyasr_session *s = tinyasr_session_new(PTR(tinyasr_models, m), l, NULL, 1, 0, err, sizeof err);
    (*env)->ReleaseStringUTFChars(env, lang, l);
    if (s == NULL) fail(env, err);
    return (jlong)(intptr_t)s;
}
FN(jbyteArray, sessionPush, jlong s, jfloatArray x, jint from, jint n) {
    float *p = samples(env, x, from, n);
    if (p == NULL) return NULL;
    const char *json = tinyasr_session_push(PTR(tinyasr_session, s), p, (size_t)n);
    free(p);
    return text(env, json);
}
FN(jbyteArray, sessionFinish, jlong s) { return text(env, tinyasr_session_finish(PTR(tinyasr_session, s))); }
FN(void, sessionFree, jlong s) { (void)env; tinyasr_session_free(PTR(tinyasr_session, s)); }

FN(jlong, fileNew, jlong m, jstring lang) {
    char err[512] = "";
    const char *l = (*env)->GetStringUTFChars(env, lang, NULL);
    if (l == NULL) return 0;
    tinyasr_file *f = tinyasr_file_new(PTR(tinyasr_models, m), l, 1, err, sizeof err);
    (*env)->ReleaseStringUTFChars(env, lang, l);
    if (f == NULL) fail(env, err);
    return (jlong)(intptr_t)f;
}
FN(void, filePush, jlong f, jfloatArray x, jint n) {
    float *p = samples(env, x, 0, n);
    if (p == NULL) return;
    tinyasr_file_push(PTR(tinyasr_file, f), p, (size_t)n);
    free(p);
}
FN(void, fileFinish, jlong f) { (void)env; tinyasr_file_finish(PTR(tinyasr_file, f)); }
FN(jbyteArray, fileNext, jlong f) { return text(env, tinyasr_file_next(PTR(tinyasr_file, f))); }
FN(jfloat, filePosition, jlong f) { (void)env; return tinyasr_file_position(PTR(tinyasr_file, f)); }
FN(void, fileFree, jlong f) { (void)env; tinyasr_file_free(PTR(tinyasr_file, f)); }

FN(jlong, lidLoad, jbyteArray model, jbyteArray vad) {
    jbyte *a = (*env)->GetByteArrayElements(env, model, NULL), *v = a ? (*env)->GetByteArrayElements(env, vad, NULL) : NULL;
    TinylidModel *m = a && v ? tinylid_load((const uint8_t *)a, (size_t)(*env)->GetArrayLength(env, model)) : NULL;
    if (m && tinylid_set_vad(m, (const uint8_t *)v, (size_t)(*env)->GetArrayLength(env, vad)) != 0) { tinylid_free(m); m = NULL; }
    if (v) (*env)->ReleaseByteArrayElements(env, vad, v, JNI_ABORT);
    if (a) (*env)->ReleaseByteArrayElements(env, model, a, JNI_ABORT);
    if (m == NULL) fail(env, "Language detection is unavailable. Choose a language.");
    return (jlong)(intptr_t)m;
}
FN(void, lidFree, jlong m) { (void)env; tinylid_free(PTR(TinylidModel, m)); }
FN(jstring, lidLanguage, jlong m, jint i) {
    const char *s = tinylid_language(PTR(TinylidModel, m), (uint32_t)i);
    return s ? (*env)->NewStringUTF(env, s) : NULL;
}
/// Probabilities of all languages, or null.
FN(jfloatArray, lidPredict, jlong m, jfloatArray x, jint n) {
    jsize count = (jsize)tinylid_num_languages(PTR(TinylidModel, m));
    float *p = samples(env, x, 0, n);
    if (p == NULL) return NULL;
    float *probs = calloc((size_t)count + 1, sizeof(float));
    jfloatArray out = NULL;
    if (probs && tinylid_predict(PTR(TinylidModel, m), p, (size_t)n, 16000, 0, probs) == 0 && (out = (*env)->NewFloatArray(env, count)) != NULL)
        (*env)->SetFloatArrayRegion(env, out, 0, count, probs);
    free(probs); free(p);
    return out;
}
/// Only the speech.
FN(jfloatArray, lidSpeech, jlong m, jfloatArray x, jint from, jint n) {
    float *p = samples(env, x, from, n);
    if (p == NULL) return NULL;
    float *speech = malloc((size_t)n * sizeof(float) + 1);
    int64_t got = speech ? tinylid_speech(PTR(TinylidModel, m), p, (size_t)n, speech) : 0;
    jfloatArray out = (*env)->NewFloatArray(env, (jsize)(got > 0 ? got : 0));
    if (out != NULL && got > 0) (*env)->SetFloatArrayRegion(env, out, 0, (jsize)got, speech);
    free(speech); free(p);
    return out;
}
