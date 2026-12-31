importScripts("./threads.js");
self.onunhandledrejection = e => postMessage({ type: "error", text: String(e.reason) });
// Recognition worker: tinyasr (WebAssembly), one Models per downloaded model, one Session per recording. All the
// session logic (streaming pass, re-decodes, Silero VAD, end of turn) is in the library; this only moves bytes and JSON.
let x = null;
const models = {};  // file -> tinyasr_models pointer
const BEAM = 1;  // beam width of the full-context pass (0: the library's default, 4; 1: greedy): greedy, beam 4 is ~20% slower in wasm
let S = 0, M = 0;
function put(b) { const p = x.tinyasr_alloc(b.length); mem().set(b, p); return [p, b.length]; }
function cstr(s) { return put(new TextEncoder().encode(s + "\0")); }
function free([p, n]) { x.tinyasr_dealloc(p, n); }
function withPcm(a, f) {
  const p = x.tinyasr_alloc(a.length * 4);
  new Float32Array(MEM.buffer, p, a.length).set(a);
  try { return f(p); } finally { x.tinyasr_dealloc(p, a.length * 4); }
}
let vad = null, para = null;

function load(file, buf) {
  if (models[file]) return;
  const a = put(new Uint8Array(buf)), v = put(vad), err = x.tinyasr_alloc(256);
  const m = x.tinyasr_load(a[0], a[1], v[0], v[1], err, 256);
  free(a); free(v);
  const e = str(err); x.tinyasr_dealloc(err, 256);
  if (!m) throw new Error(e || "could not load " + file);
  if (para) {
    const pb = put(para), pe = x.tinyasr_alloc(256);
    x.tinyasr_set_para(m, pb[0], pb[1], pe, 256);
    free(pb); x.tinyasr_dealloc(pe, 256);
  }
  if (H) x.tinyasr_set_parallel_for(m, x.tinyasr_web_parallel_for(), 0, H + 1);
  for (const key of Object.keys(models)) {
    if (!S || models[key] !== M) { x.tinyasr_free(models[key]); delete models[key]; }
  }
  models[file] = m;
}
// A session / file takes exactly one language (tinylid picks it, below); without one, or with several, the library
// returns NULL and says why
function create(make, lang) {
  const l = cstr(lang || ""), err = x.tinyasr_alloc(512);
  mem()[err] = 0;
  const p = make(l[0], err, 512), e = str(err);
  free(l); x.tinyasr_dealloc(err, 512);
  if (!p) throw new Error(e || "could not start recognition");
  return p;
}
// A pause ends a session and the next one goes on: `said` has the words before it, `at` the samples before it.
let at = 0, heard = 0, said = [], now = [];
function read(p) {
  const ev = JSON.parse(str(p));
  for (const e of ev) {
    for (const w of [...e.words || [], ...e.open || [], ...e.tail || []]) w.start = at / 16000 + Math.max(0, Math.min(w.start, heard / 16000 - 0.01));
    if (e.type === "commit") now.push(...e.words);
    if (e.type === "replace") { now = e.words; e.words = [...said, ...now]; }
  }
  return ev;
}
function begin(m, from) {
  if (!from) said = [];
  M = models[m.file];
  S = newSession(m.lang);
  at = from; heard = 0; now = [];
}
function push(pcm) {
  heard += pcm.length;
  return read(withPcm(pcm, p => x.tinyasr_session_push(S, p, pcm.length)));
}
function finish() {
  const ev = read(x.tinyasr_session_finish(S));
  x.tinyasr_session_free(S); S = 0;
  said = [...said, ...now];
  return ev;
}
const newSession = lang => create((l, err, n) => x.tinyasr_session_new(M, l, x.tinyasr_clock(), BEAM, 0, err, n), lang);
function stop() {
  if (!S) return;
  postMessage({ type: "events", ev: finish() });
}

onmessage = async ev => {
  const m = ev.data;
  try {
    if (m.type === "init") {
      vad = new Uint8Array(m.vad);
      para = m.para ? new Uint8Array(m.para) : null;
      x = await instantiate(m, "tinyasr");
      postMessage({ type: "ready", threads: H + 1 });
    } else if (m.type === "model") {
      const t = performance.now();
      load(m.file, m.buf);
      postMessage({ type: "loaded", file: m.file, ms: performance.now() - t });
    } else if (m.type === "start") {
      stop();
      begin(m, m.at);
      postMessage({ type: "started" });
    } else if (m.type === "discard") {
      // a part that never began, without events; with `all` the recording is over
      if (S) { x.tinyasr_session_free(S); S = 0; }
      if (m.all) said = now = [];
    } else if (m.type === "replay") {
      // auto-detect switched the language: the old session is dropped (no events), a new one hears the recording so far
      if (S) { x.tinyasr_session_free(S); S = 0; }
      begin(m, 0);
      const ev = [];
      m.chunks.forEach((pcm, i) => {
        if (i && m.parts.includes(i)) { ev.push(...finish()); begin(m, at + heard); }
        ev.push(...push(Float32Array.from(pcm, v => v / 32768)));
      });
      postMessage({ type: "events", reset: true, ev });
      if (m.finish) stop();
    } else if (m.type === "audio") {
      if (S) postMessage({ type: "events", ev: push(m.x) });
    } else if (m.type === "stop") {
      stop(); postMessage({ type: "stopped" });
    } else if (m.type === "file") {
      stop();
      const t = performance.now();
      const totalSec = m.x.length / 16000;
      const f = create((l, err, n) => x.tinyasr_file_new(models[m.file], l, BEAM, err, n), m.lang);
      const drain = () => {
        for (let r; (r = x.tinyasr_file_next(f));) {
          postMessage({ type: "events", ev: [{ type: "commit", words: JSON.parse(str(r)) }] });
          postMessage({ type: "progress", done: totalSec > 0 ? Math.min(1, x.tinyasr_file_position(f) / totalSec) : 1, lang: str(x.tinyasr_file_lang(f)) });
        }
      };
      for (let off = 0; off < m.x.length; off += 80000) {
        const ch = m.x.subarray(off, Math.min(off + 80000, m.x.length));
        withPcm(ch, p => x.tinyasr_file_push(f, p, ch.length));
        drain();
      }
      x.tinyasr_file_finish(f);
      drain();
      const lang = str(x.tinyasr_file_lang(f));
      x.tinyasr_file_free(f);
      postMessage({ type: "filedone", rtf: (performance.now() - t) / 1000 / totalSec, lang });
    }
  } catch (err) { postMessage({ type: "error", text: String(err && err.stack || err) }); }
};
