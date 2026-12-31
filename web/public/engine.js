import { BASE, MODELS, MODEL_OF, base, code } from "./packs.js";
export { langName } from "./packs.js";

const url = path => new URL(path, import.meta.url);
const failure = (code, message = code) => Object.assign(new Error(message), { code });
const check = signal => { if (signal?.aborted) throw failure("aborted"); };

let reloadPending;
export async function registerServiceWorker() {
  if (reloadPending) return reloadPending;
  const sw = navigator.serviceWorker;
  if (!sw) throw Error("Service workers require HTTPS or localhost");
  const registration = await sw.register(url("sw.js"), { updateViaCache: "none" });
  if (!sw.controller) {
    if (!registration.active) {
      const worker = registration.installing || registration.waiting;
      await new Promise((resolve, reject) => {
        function changed() {
          if (worker && !["activated", "redundant"].includes(worker.state)) return;
          worker?.removeEventListener("statechange", changed);
          if (worker?.state === "activated") resolve();
          else reject(Error("Offline shell installation failed"));
        }
        worker?.addEventListener("statechange", changed);
        changed();
      });
    }
    const guard = "tinyasr.reload:" + registration.scope;
    try {
      if (!self.crossOriginIsolated && !sessionStorage.getItem(guard)) {
        sessionStorage.setItem(guard, "1");
        location.reload();
        // UI setup resumes in the next document only.
        return reloadPending = new Promise(() => {});
      }
    } catch { /* Without session storage, keep single-thread mode. */ }
  }
  return reloadPending || { controlled: !!sw.controller };
}

const storage = () => caches.open("tinyasr-packs:" + url("./"));
// New keys carry both file identity and revision. Also read the original hash-only cache.
const prefix = file => url("packs/" + file + "/").href;
const key = m => prefix(m.file) + m.sha256;
function versions(keys, m) {
  const legacy = url("packs/" + m.originalHash).href;
  return keys.filter(k => k.startsWith(prefix(m.file)) || k === legacy);
}
const entries = async cache => (await cache.keys()).map(r => r.url);

export async function listPacks() {
  const keys = await entries(await storage());
  return MODELS.map(m => ({
    file: m.file, name: m.name, langs: [...m.langs], bytes: m.bytes, installed: versions(keys, m).length > 0
  }));
}

function preferred(packs) {
  for (const locale of navigator.languages) {
    const lang = base(locale) === "nb" ? "no" : base(locale);
    const target = MODELS[MODEL_OF[lang]];
    if (!target) continue;
    const variant = code(target.file, lang);
    const pack = packs.find(m => m.file === target.file) || packs.find(m => m.langs.includes(variant));
    if (pack) return { pack, lang: pack.langs.find(l => l.toLowerCase() === locale.toLowerCase()) || variant };
  }
  return { pack: packs[0], lang: packs[0]?.langs[0] };
}

export function suggestPack() {
  return preferred(MODELS).pack.file;
}

// A version upgrade needs exclusive access across tabs. On browsers without Web Locks,
// keep the upgrading connection open through the operation. Closing the tab releases it.
async function withDatabaseLock(name, work) {
  function open(version) {
    return new Promise((resolve, reject) => {
      const request = indexedDB.open(name, version);
      let upgraded = false;
      request.onupgradeneeded = () => { upgraded = true; };
      request.onsuccess = () => resolve({ db: request.result, upgraded });
      request.onerror = () => reject(request.error);
    });
  }
  for (;;) {
    const { db } = await open();
    const version = db.version + 1;
    db.close();
    let attempt;
    try { attempt = await open(version); }
    catch (err) { if (err.name === "VersionError") continue; throw err; }
    try {
      if (attempt.upgraded) return await work();
    } finally { attempt.db.close(); }
  }
}

function withPackLock(file, signal, work) {
  const name = "tinyasr-pack-lock:" + prefix(file);
  if (navigator.locks) return navigator.locks.request(name, signal ? { signal } : {}, work);
  if (!signal) return withDatabaseLock(name, work);
  // An IDB upgrade request cannot be cancelled. Let the caller leave the queue immediately;
  // when its turn arrives, the aborted request closes its connection without touching the pack.
  return new Promise((resolve, reject) => {
    const abort = () => reject(failure("aborted"));
    signal.addEventListener("abort", abort, { once: true });
    withDatabaseLock(name, () => {
      signal.removeEventListener("abort", abort);
      check(signal);
      return work();
    }).then(resolve, reject).finally(() => signal.removeEventListener("abort", abort));
  });
}

function packsChanged() {
  if (typeof BroadcastChannel === "undefined") return;
  const channel = new BroadcastChannel("tinyasr-packs");
  channel.postMessage({ type: "packs" });
  channel.close();
}

async function downloadPack(m, signal, onProgress) {
  const response = await fetch(BASE + m.file + ".gz", { signal, cache: "no-store" });
  if (!response.ok) throw failure("http", "Download failed (" + response.status + ")");
  const reader = response.body.getReader();
  const data = new Uint8Array(m.bytes);
  let offset = 0;
  for (;;) {
    const { value, done } = await reader.read();
    if (done) break;
    if (offset + value.length > m.bytes) {
      await reader.cancel();
      throw failure("integrity");
    }
    data.set(value, offset);
    offset += value.length;
    onProgress?.(offset, m.bytes);
    check(signal);
  }
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", data));
  const hash = Array.from(digest, b => b.toString(16).padStart(2, "0")).join("");
  if (offset !== m.bytes || hash !== m.sha256) throw failure("integrity");
  return data;
}

export async function installPack(file, { onProgress, signal } = {}) {
  const m = MODELS.find(m => m.file === file);
  if (!m) throw failure("http", "Unknown pack");
  check(signal);
  try {
    await withPackLock(file, signal, async () => {
      check(signal);
      const cache = await storage();
      const old = versions(await entries(cache), m);
      if (old.includes(key(m))) return;
      const data = await downloadPack(m, signal, onProgress);
      check(signal);
      await cache.put(key(m), new Response(data));
      if (signal?.aborted) {
        await cache.delete(key(m));
        throw failure("aborted");
      }
      await Promise.all(old.map(k => cache.delete(k)));
      packsChanged();
    });
  } catch (e) {
    check(signal);
    if (typeof e.code === "string") throw e;
    throw failure(e.name === "QuotaExceededError" ? "quota" : e instanceof TypeError ? "offline" : "http", e.message);
  }
}

export async function removePack(file) {
  const model = MODELS.find(m => m.file === file);
  if (!model) return;
  await withPackLock(file, undefined, async () => {
    const cache = await storage();
    const keys = versions(await entries(cache), model);
    if (!keys.length) return;
    await Promise.all(keys.map(k => cache.delete(k)));
    packsChanged();
  });
}

export async function storageInfo() {
  const { usage = 0, quota = 0 } = await navigator.storage?.estimate?.() || {};
  return { usage, quota, persisted: await navigator.storage?.persisted?.() || false };
}

export async function requestPersistence() {
  return await navigator.storage?.persist?.() || false;
}

async function vendor(path) {
  const response = await fetch(url("vendor/" + path));
  if (!response.ok) throw Error("Missing " + path);
  return response.arrayBuffer();
}

// Some static hosts automatically decompress .gz responses.
async function gunzip(buf) {
  if (new Uint8Array(buf)[0] !== 0x1f) return buf;
  return new Response(new Response(buf).body.pipeThrough(new DecompressionStream("gzip"))).arrayBuffer();
}

async function pick(name) {
  const relaxed = await vendor(name + "-relaxed.wasm").catch(() => null);
  return relaxed && WebAssembly.validate(relaxed) ? relaxed : vendor(name + ".wasm");
}

let asr, lid, booting, languages, active;
function shutdown() {
  asr?.terminate();
  lid?.terminate();
  asr = lid = booting = null;
}

// Each worker processes one request at a time. Audio events may arrive between replies.
function send(worker, message, reply, signal) {
  check(signal);
  return new Promise((resolve, reject) => {
    const abort = () => finish(failure("aborted"));
    function finish(err, result) {
      signal?.removeEventListener("abort", abort);
      worker.removeEventListener("message", receive);
      worker.removeEventListener("error", failed);
      if (err) reject(err);
      else resolve(result);
    }
    function failed(e) { finish(Error(e.message)); }
    function receive({ data }) {
      if (data.type === reply) finish(null, data);
      if (data.type === "error") finish(Error(data.text));
    }
    worker.addEventListener("message", receive);
    worker.addEventListener("error", failed);
    signal?.addEventListener("abort", abort);
    worker.postMessage(message, [message.x?.buffer, message.buf].filter(Boolean));
  });
}

async function boot() {
  const threads = self.crossOriginIsolated && typeof SharedArrayBuffer === "function"
    ? Math.min(4, navigator.hardwareConcurrency || 1) : 1;
  const [wasm, mt, vad, para, model] = await Promise.all([
    pick("tinyasr"), threads > 1 ? pick("tinyasr-mt").catch(() => null) : null,
    vendor("silero_vad.onnx.gz").then(gunzip),
    ...["tinypar.tpar.gz", "tinylid.bin.gz"].map(p => vendor(p).then(gunzip).catch(() => null))
  ]);
  asr = new Worker(url("workers/recognizer.js"));
  asr.onerror = e => active?.fatal?.(e.message);
  asr.onmessage = ({ data }) => {
    const emit = active?.emit;
    if (!emit) return;
    if (data.reset) emit({ type: "reset" });
    if (data.type === "events") data.ev.forEach(emit);
    if (data.type === "progress") emit({ type: "progress", done: data.done });
    if (data.type === "error" && active.fatal) active.fatal(data.text);
    else if (data.type === "error") emit({ type: "error", message: data.text });
  };
  const msg = { type: "init", wasm, mt, threads };
  async function initLid() {
    if (!model) return;
    try {
      lid = new Worker(url("workers/lid.js"));
      languages = (await send(lid, { ...msg, model }, "ready")).langs;
    } catch {
      lid?.terminate();
      lid = null;
    }
  }
  const [ready] = await Promise.all([send(asr, { ...msg, vad, para }, "ready"), initLid()]);
  return { threads: ready.threads };
}

export function init() {
  return booting ||= boot().catch(err => { shutdown(); throw err; });
}

async function load(file, signal) {
  const cache = await storage();
  const model = MODELS.find(m => m.file === file);
  const keys = versions(await entries(cache), model);
  const version = keys.includes(key(model)) ? key(model) : keys.at(-1);
  const cached = version && await cache.match(version);
  if (!cached) throw failure("no-pack");
  if (asr.loaded === version) return;
  const buf = await gunzip(await cached.arrayBuffer());
  await send(asr, { type: "model", file, buf }, "loaded", signal);
  asr.loaded = version;
}

const LID_AT = [[1, 0.85], [2, 0.75], [5, 0.6], [10, 0.6], [20, 0.6]];
// An unsure answer (at Stop, or for a file) replaces the current / remembered language only from this probability: on 949 unsure clips
// (0.7-2.5 s of en / ru / uk speech) the top language was right in 15-34% below it, in 51-55% above
const LID_MOVE = 0.4;
// Only the speech, as in the tinylid demo: 30 ms frames louder than the mic's own noise floor (+12 dB, at least
// -55 dBFS), plus 200 ms around them. Pauses and room noise never reach tinylid.
function speechOnly(a) {
  const hop = 480, nf = Math.floor(a.length / hop);
  if (!nf) return a.subarray(0, 0);
  const db = new Float32Array(nf);
  for (let f = 0; f < nf; f++) {
    let e = 0;
    for (let i = f * hop; i < (f + 1) * hop; i++) e += a[i] * a[i];
    db[f] = 10 * Math.log10(e / hop + 1e-12);
  }
  const floor = [...db].sort((x, y) => x - y)[Math.floor(nf * 0.1)];
  const thr = Math.max(floor + 12, -55), pad = Math.round(0.2 / 0.03);
  const keep = new Uint8Array(nf);
  for (let f = 0; f < nf; f++) if (db[f] > thr) for (let g = Math.max(0, f - pad); g <= Math.min(nf - 1, f + pad); g++) keep[g] = 1;
  const out = new Float32Array(keep.reduce((s, k) => s + k, 0) * hop);
  let o = 0;
  for (let f = 0; f < nf; f++) if (keep[f]) { out.set(a.subarray(f * hop, (f + 1) * hop), o); o += hop; }
  return out;
}

async function begin({ file, lang, onEvent, signal }) {
  if (active) throw Error("Recognition already running");
  const rec = active = { emit: onEvent || (() => {}), auto: lang === "auto", signal };
  try {
    check(signal);
    rec.packs = (await listPacks()).filter(m => m.installed);
    let pack = rec.packs.find(m => m.file === file && m.langs.includes(lang));
    if (rec.auto) {
      try { rec.saved = localStorage.getItem("tinyasr.lang"); } catch {}
      pack = rec.packs.find(m => m.langs.includes(rec.saved));
      if (!pack) {
        rec.saved = null;
        ({ pack, lang } = preferred(rec.packs));
      }
      lang = rec.saved || lang;
    }
    if (!pack) throw failure("no-pack");
    rec.file = pack.file;
    rec.lang = lang;
    await init();
    if (rec.auto && !lid) throw Error("Language detection unavailable. Choose a language manually.");
    check(signal);
    return rec;
  } catch (e) {
    active = null;
    throw e;
  }
}

function announce(rec) {
  rec.emit({ type: "lang", lang: rec.lang, p: rec.auto ? rec.p || 0 : null });
  try {
    if (rec.confirmed) localStorage.setItem("tinyasr.lang", rec.lang);
    if (!rec.auto) localStorage.setItem("tinyasr.variant." + base(rec.lang), rec.lang);
  } catch {}
}

async function detect(rec, speech, seconds, threshold, fallback = false) {
  const x = speech.slice(0, seconds * 16000);
  const { probs } = await send(lid, { type: "predict", x }, "probs", rec.signal);
  if (!probs) return;
  const ranked = Array.from(probs, (p, i) => ({ p, lang: languages[i] })).sort((a,b) => b.p - a.p);
  const best = ranked[0];
  const sure = best.p >= threshold && best.lang !== "other";
  if (!sure && !fallback) return;
  for (const { p, lang } of ranked.slice(0, 5)) {
    const preferred = MODELS[MODEL_OF[lang]];
    if (!preferred) continue;
    const variant = code(preferred.file, lang);
    const pack = rec.packs.find(m => m.file === preferred.file) ||
      rec.packs.find(m => m.langs.includes(variant));
    if (!pack) {
      if (sure && lang === best.lang && rec.missing !== lang) {
        rec.missing = lang;
        rec.emit({ type: "missing-pack", lang, file: preferred.file });
      }
      continue;
    }
    if ((!sure || lang !== best.lang) && (!fallback || p < (rec.saved || rec.live ? LID_MOVE : 0.1))) return;
    if (rec.confirmed && rec.lang !== variant && p < 0.8) return;
    const switched = rec.lang !== variant || rec.file !== pack.file;
    if (rec.live && switched) {
      await load(pack.file);
      if (rec.failed) return;
      asr.postMessage({ type: "replay", file: pack.file, lang: variant, chunks: rec.chunks, parts: rec.parts });
    }
    Object.assign(rec, { file: pack.file, lang: variant, p, confirmed: sure && lang === best.lang });
    if (rec.live) announce(rec);
    return true;
  }
}

async function decode(blob) {
  try {
    const decoder = new OfflineAudioContext(1, 1, 16000);
    const audio = await decoder.decodeAudioData(await blob.arrayBuffer());
    if (audio.numberOfChannels === 1) return audio.getChannelData(0).slice();
    const ctx = new OfflineAudioContext(1, audio.length, 16000);
    const source = ctx.createBufferSource();
    source.buffer = audio;
    source.connect(ctx.destination);
    source.start();
    return (await ctx.startRendering()).getChannelData(0).slice();
  } catch (err) {
    throw failure("decode", err.message);
  }
}

export async function transcribeFile(blob, options) {
  const rec = await begin(options);
  const { signal, emit } = rec;
  try {
    const x = await decode(blob), seconds = x.length / 16000;
    check(signal);
    if (rec.auto) {
      const speech = speechOnly(x);
      const sec = Math.min(30, speech.length / 16000);
      if (sec >= 0.5) {
        for (const [s, p] of [[sec, 0.6], ...LID_AT.slice().reverse()]) {
          if (s <= sec && await detect(rec, speech, s, p)) break;
        }
        if (!rec.confirmed) await detect(rec, speech, sec, 0.6, true);
      }
    }
    announce(rec);
    await load(rec.file, signal);
    const { rtf } = await send(asr, { type: "file", x, file: rec.file, lang: rec.lang }, "filedone", signal);
    emit({ type: "progress", done: 1 });
    return { lang: rec.lang, seconds, rtf };
  } catch (err) {
    if (err.code !== "decode") shutdown();
    throw err;
  } finally {
    active = null;
  }
}

// Bound detection scans and replay, even on a silent input.
const DETECTION_LIMIT = 60 * 16000;
const RECORDING_LIMIT = 30 * 60 * 16000;
const QUIET = 10 * 16000;
const HIDDEN = "Recording stopped because Earshot was no longer in view.";
function allSpeech(rec) {
  const x = new Float32Array(rec.length);
  let offset = 0;
  for (const c of rec.chunks) {
    for (let i = 0; i < c.length; i++) x[offset++] = c[i] / 32768;
  }
  return speechOnly(x);
}

function autoStep(rec) {
  if (rec.length > DETECTION_LIMIT || rec.pending || rec.step >= LID_AT.length || rec.length < rec.next) return;
  const [seconds, threshold] = LID_AT[rec.step];
  if (rec.length < seconds * 16000) return;
  rec.next = rec.length + 8000;
  const speech = allSpeech(rec);
  if (speech.length < seconds * 16000) return;
  rec.step++;
  rec.pending = detect(rec, speech, seconds, threshold)
    .catch(e => rec.fatal(e.message))
    .finally(() => { rec.pending = null; });
}

export async function startLive(options) {
  let rec;
  let stream, ctx, node, source, stopping, pausing, resuming, paused = false, watch, flushed, reason;
  let opening = true, asking = false, away = false, gone = null;
  let peak = 0, heard = 0, quiet = 0, retrying = false, retried = false;
  const stop = () => stopping ||= finish();
  function end(message) {
    reason ||= message;
    stop();
  }
  const interrupted = () => end("Microphone interrupted. Recording stopped.");
  // While the microphone opens there is no part to end yet: it is let go at once, and open() rejects.
  function cancel() {
    gone ||= failure("hidden", HIDDEN);
    stream?.getTracks().forEach(t => t.stop());
  }
  const hidden = () => {
    if (!document.hidden) return;
    if (!opening) end(HIDDEN);
    else if (asking) away = true;
    else cancel();
  };
  const left = () => opening ? cancel() : interrupted();

  function look() {
    document.addEventListener("visibilitychange", hidden);
    window.addEventListener("pagehide", left);
  }

  function unwatch() {
    clearInterval(watch);
    document.removeEventListener("visibilitychange", hidden);
    window.removeEventListener("pagehide", left);
    stream?.getTracks().forEach(t => { t.onended = null; });
    if (ctx) ctx.onstatechange = null;
  }

  function close() {
    unwatch();
    stream?.getTracks().forEach(t => t.stop());
    if (node) node.port.onmessage = null;
    ctx?.close();
    stream = ctx = node = null;
  }

  // Takes in what was said so far and lets go of the microphone.
  async function endPart() {
    // Drain queued audio before disconnecting. A suspended device may never acknowledge.
    await new Promise(resolve => {
      const timer = setTimeout(resolve, 500);
      flushed = () => { clearTimeout(timer); resolve(); };
      node.port.postMessage("flush");
    });
    close();
    try {
      await rec.pending;
      if (rec.auto && !rec.failed && !rec.confirmed && rec.length && rec.length <= DETECTION_LIMIT) {
        const speech = allSpeech(rec);
        const sec = speech.length / 16000;
        if (sec >= 0.5 && sec <= 30) await detect(rec, speech, sec, 0.6, true);
      }
      if (!rec.failed) await send(asr, { type: "stop" }, "stopped");
    } catch (err) {
      rec.failed = true;
      end(err.message);
    }
  }

  // The seconds recorded so far, or null when the recording ended instead.
  async function pause() {
    if (stopping || pausing || paused) return null;
    unwatch();  // from here on it does not matter whether the page is in view
    if (quiet >= QUIET) rec.emit({ type: "quiet", on: false });
    pausing = endPart();
    await pausing;
    pausing = null;
    paused = true;
    return stopping ? null : rec.length / 16000;
  }

  // Rejects when the microphone does not open; the recording is then still paused.
  async function resume() {
    if (stopping || resuming || !paused) throw failure("aborted");
    resuming = opening = true;
    gone = null;
    look();
    try {
      await open();
      paused = false;
    } finally {
      resuming = false;
    }
  }

  async function finish() {
    if (pausing) await pausing;
    else if (!paused) await endPart();
    close();
    // also a part that was about to begin
    if (rec.failed) shutdown();
    else asr.postMessage({ type: "discard", all: true });
    active = null;
    const result = { wav: wav(rec.chunks), seconds: rec.length / 16000, failed: !!rec.failed };
    rec.chunks = [];
    if (reason) rec.emit({ type: "error", message: reason });
    return result;
  }

  function connect() {
    const track = stream.getAudioTracks()[0];
    if (document.hidden) throw failure("hidden", HIDDEN);
    if (!track || track.readyState === "ended") throw failure("mic-missing");
    track.onended = interrupted;
    source = ctx.createMediaStreamSource(stream);
    source.connect(node);
  }

  async function retryInput() {
    const mine = ctx, over = () => stopping || pausing || ctx !== mine;
    retrying = retried = true;
    source.disconnect();
    stream.getTracks().forEach(t => t.stop());
    try {
      const next = await navigator.mediaDevices.getUserMedia({ audio: true });
      if (over()) return next.getTracks().forEach(t => t.stop());
      stream = next;
      heard = peak = 0;
      connect();
    } catch {
      if (!over()) interrupted();
    } finally {
      if (ctx === mine) retrying = false;
    }
  }

  function chunk({ data }) {
    if (data === "flushed") return flushed?.();
    const x = data.subarray(0, RECORDING_LIMIT - rec.length);
    if (!x.length) return;
    let energy = 0, loudest = 0;
    const pcm = new Int16Array(x.length);
    for (let i = 0; i < x.length; i++) {
      loudest = Math.max(loudest, Math.abs(x[i]));
      energy += x[i] * x[i];
      pcm[i] = Math.max(-32768, Math.min(32767, Math.round(x[i] * 32768)));
    }
    peak = Math.max(peak, loudest);
    rec.chunks.push(pcm);
    rec.length += x.length;
    heard += x.length;
    if (rec.failed) return;
    asr.postMessage({ type: "audio", x }, [x.buffer]);
    rec.emit({ type: "level", rms: Math.min(1, Math.sqrt(energy / pcm.length)), seconds: rec.length / 16000 });
    if (stopping) return;
    if (rec.length >= RECORDING_LIMIT) return end("Recording stopped at the 30-minute limit.");
    if (pausing) return;
    const silent = quiet >= QUIET;
    quiet = loudest < 0.001 ? quiet + pcm.length : 0;
    if (silent !== (quiet >= QUIET)) rec.emit({ type: "quiet", on: !silent });
    if (!retrying && heard >= 32000 && peak < 0.001) {
      if (!retried) return void retryInput();
      return end('No sound from microphone "' + (stream.getAudioTracks()[0]?.label || "default") + '". Check mute and input settings.');
    }
    if (rec.auto) autoStep(rec);
  }

  // Opens the microphone and starts a part. The model is loaded by the first one: after that, its pack may be removed.
  async function open() {
    const go = () => { if (stopping) throw failure("aborted"); if (gone) throw gone; };
    let begun = false;
    heard = peak = quiet = 0;
    retrying = retried = false;
    try {
      go();
      // The browser's question may hide the page. There is none when the permission is there already.
      asking = true;
      away = false;
      const before = navigator.permissions?.query({ name: "microphone" }).then(p => p.state, () => {});
      try {
        stream = await navigator.mediaDevices.getUserMedia({
          audio: { echoCancellation: false, noiseSuppression: false, autoGainControl: false }
        });
      } catch (err) {
        throw failure(["NotAllowedError", "SecurityError"].includes(err.name) ? "mic-denied"
          : ["NotReadableError", "AbortError"].includes(err.name) ? "mic-busy" : "mic-missing", err.message);
      } finally {
        asking = false;
      }
      hidden();
      if (await before === "granted" && away) cancel();
      go();
      ctx = new AudioContext();
      await Promise.all([ctx.resume(), ctx.audioWorklet.addModule(url("workers/mic.js")), !paused && load(rec.file)]);
      go();
      node = new AudioWorkletNode(ctx, "p");
      begun = true;
      await send(asr, { type: "start", file: rec.file, lang: rec.lang, at: rec.length }, "started");
      go();
      if (!paused) {
        rec.fatal = message => {
          rec.failed = true;
          end(message);
        };
        announce(rec);
      }
      node.port.onmessage = chunk;
      connect();
      opening = false;
    } catch (err) {
      close();
      if (begun && !stopping) asr?.postMessage({ type: "discard" });
      throw err;
    }
    if (rec.parts.at(-1) !== rec.chunks.length) rec.parts.push(rec.chunks.length);
    let lastTick = Date.now();
    watch = setInterval(() => {
      const now = Date.now();
      if (now - lastTick > 5000 || (!retrying && stream.getAudioTracks()[0]?.readyState === "ended")) interrupted();
      lastTick = now;
    }, 1000);
    ctx.onstatechange = () => { if (ctx.state !== "running") interrupted(); };
  }

  look();
  try {
    rec = await begin(options);
  } catch (err) {
    unwatch();
    throw err;
  }
  // A pause ends a part. `parts` has the index of the first chunk of each part.
  Object.assign(rec, { live: true, chunks: [], parts: [0], length: 0, step: 0, next: 0 });
  try {
    await open();
    return { stop, pause, resume };
  } catch (err) {
    active = null;
    throw err;
  }
}
function wav(chunks) {
  const n = chunks.reduce((a, c) => a + c.length, 0), b = new DataView(new ArrayBuffer(44));
  const str = (o, t) => [...t].forEach((ch, i) => b.setUint8(o + i, ch.charCodeAt(0)));
  str(0, "RIFF"); b.setUint32(4, 36 + 2 * n, true); str(8, "WAVEfmt "); b.setUint32(16, 16, true);
  b.setUint16(20, 1, true); b.setUint16(22, 1, true); b.setUint32(24, 16000, true); b.setUint32(28, 32000, true);
  b.setUint16(32, 2, true); b.setUint16(34, 16, true); str(36, "data"); b.setUint32(40, 2 * n, true);
  return new Blob([b, ...chunks], { type: "audio/wav" });
}
