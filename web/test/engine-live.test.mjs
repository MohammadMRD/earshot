import test from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { existsSync, readFileSync, mkdirSync, cpSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { resolve } from "node:path";
import { createServer } from "node:http";
import { chromium } from "playwright-core";
import { BASE, MODELS } from "../public/packs.js";

mkdirSync(".cache", { recursive: true });
function speech(name, voice, text) {
  const path = resolve(".cache", name);
  if (!existsSync(path + ".wav")) {
    execFileSync("say", ["-v", voice, "-r", "145", "-o", path + ".aiff", text]);
    execFileSync("afconvert", ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", path + ".aiff", path + ".wav"]);
  }
  return path + ".wav";
}
const voice = speech("voice", "Samantha", "Hello world. This is a test of speech recognition. The weather is beautiful today.");
const english = MODELS[0].file;
const manual = { file: english, lang: "en" };

test("real live recognition, replay, failures and language detection", { timeout: 120000 }, async t => {
  const root = mkdtempSync(tmpdir() + "/tiny-live-");
  t.after(() => rmSync(root, { recursive: true }));
  for (const name of ["vendor", "workers", "engine.js", "packs.js"]) cpSync("public/" + name, root + "/" + name, {recursive:true});
  writeFileSync(root + "/index.html", "<!doctype html><title>engine</title>");
  writeFileSync(root + "/packs.js", readFileSync(root + "/packs.js","utf8").replace(BASE, "/models/"));
  // lets a test see what the recognizer still holds
  writeFileSync(root + "/workers/recognizer.js", readFileSync(root + "/workers/recognizer.js", "utf8") + '\naddEventListener("message", e => { if (e.data.type === "probe") postMessage({ type: "probe", session: !!S, words: said.length + now.length }); });\n');
  const server = createServer((req,res) => {
    try {
      if (req.url.startsWith("/models/")) return res.end(readFileSync(".cache/" + req.url.split("/").pop()));
      res.setHeader("Content-Type", req.url.endsWith(".js") ? "text/javascript" : "text/html");
      res.end(readFileSync(root + req.url));
    } catch { res.writeHead(404).end(); }
  });
  await new Promise(r => server.listen(0, "127.0.0.1", r));
  t.after(() => server.close());
  const browser = await chromium.launch({ channel: "chrome", args: [
    "--use-fake-ui-for-media-stream", "--use-fake-device-for-media-stream",
    "--use-file-for-fake-audio-capture=" + voice
  ] });
  t.after(async () => { await page.context().close(); await browser.close(); });
  const page = await browser.newPage({ locale: "uk-UA" });
  page.setDefaultTimeout(12000);
  await page.goto("http://127.0.0.1:" + server.address().port + "/index.html");
  async function setup() {
    await page.evaluate(async () => {
      window.engine = await import("./engine.js");
      window.run = async opts => {
        window.events = [];
        window.session = await engine.startLive({ ...opts, onEvent: e => events.push(e) });
      };
      window.file = async ({ data, options }) => {
        const events = [];
        const blob = new Blob([Uint8Array.from(atob(data), c => c.charCodeAt(0))]);
        const { lang } = await engine.transcribeFile(blob, { ...options, onEvent: e => events.push(e) });
        return { lang, text: events.flatMap(e => e.words || []).map(w => w.text).join(" ") };
      };
    });
  }
  await setup();
  async function install(file) {
    const path = ".cache/" + file + ".gz";
    const url = BASE + file + ".gz";
    if (!existsSync(path)) execFileSync("curl", ["-fsSL", "--retry", "2", url, "-o", path]);
    await page.evaluate(file => engine.installPack(file), file);
  }
  await install(english);
  await t.test("Ukrainian initial choice, English replay and ended track", async () => {
    await page.evaluate(async data => {
      const get = navigator.mediaDevices.getUserMedia.bind(navigator.mediaDevices);
      window.playback = new AudioContext();
      const dst = playback.createMediaStreamDestination();
      const src = playback.createBufferSource();
      src.buffer = await playback.decodeAudioData(Uint8Array.from(atob(data), c => c.charCodeAt(0)).buffer);
      src.connect(dst);
      window.track = dst.stream.getAudioTracks()[0];
      navigator.mediaDevices.getUserMedia = async () => dst.stream;
      await run({ lang: "auto" });
      navigator.mediaDevices.getUserMedia = get;
      src.start();
    }, readFileSync(voice).toString("base64"));
    await page.waitForTimeout(6200);
    await page.evaluate(() => track.stop());
    await page.waitForFunction(() => events.some(e => e.type === "error"));
    const result = await page.evaluate(async () => ({
      reset: events.some(e => e.type === "reset"),
      first: events.find(e => e.type === "lang").lang,
      text: events.slice(events.findIndex(e => e.type === "reset")).flatMap(e => e.words || []).map(w => w.text).join(" "),
      size: (await session.stop()).wav.size
    }));
    console.log("Replay", result);
    assert.ok(result.reset);
    assert.equal(result.first, "uk");
    assert.match(result.text, /test.*speech|weather.*beautiful/is);
    assert.ok(result.size > 32000);
    await page.evaluate(() => playback.close());
  });
  await t.test("busy main thread drains queued audio", async () => {
    const samples = await page.evaluate(async opts => {
      await run(opts);
      await new Promise(r => setTimeout(r, 400));
      const start = performance.now();
      while (performance.now() - start < 1000) {}
      return ((await session.stop()).wav.size - 44) / 2;
    }, manual);
    console.log("Queued samples", samples);
    assert.ok(samples > 16000);
  });
  await t.test("one fatal worker error, WAV retained, fresh worker recovers", async () => {
    await page.evaluate(async opts => {
      const send = Worker.prototype.postMessage;
      Worker.prototype.postMessage = function(msg, ...args) {
        if (msg.type === "audio") {
          Worker.prototype.postMessage = send;
          return send.call(this, { type: "audio", x: null });
        }
        return send.call(this, msg, ...args);
      };
      await run(opts);
    }, manual);
    await page.waitForFunction(() => events.some(e => e.type === "error"));
    const [count, size] = await page.evaluate(async () => [events.filter(e => e.type === "error").length, (await session.stop()).wav.size]);
    assert.equal(count, 1);
    assert.ok(size > 44);
    const result = await page.evaluate(args => file(args), {data:readFileSync(voice).toString("base64"), options:manual});
    assert.match(result.text, /hello.*world/i);
  });
  /** A microphone whose sound the test plays: say(), and tone(hz). window.mics has every stream handed out. */
  const studio = () => page.evaluate(async data => {
    window.playback = new AudioContext(); window.mics = []; window.out = playback.createGain();
    const speech = await playback.decodeAudioData(Uint8Array.from(atob(data), c => c.charCodeAt(0)).buffer);
    window.say = async () => { await wait(300); return new Promise(done => { const s = playback.createBufferSource(); s.buffer = speech; s.connect(out); s.onended = done; s.start(); }); };
    window.tone = hz => { const o = playback.createOscillator(), g = playback.createGain(); g.gain.value = 0.3; o.frequency.value = hz; o.connect(g).connect(out); o.start(); return () => o.stop(); };
    window.wait = ms => new Promise(r => setTimeout(r, ms));
    navigator.mediaDevices.getUserMedia = async () => { const d = playback.createMediaStreamDestination(); out.connect(d); mics.push(d.stream); return d.stream; };
    window.open = () => mics.filter(m => m.getTracks().some(t => t.readyState === "live")).length;
    const post = window.realPost ??= Worker.prototype.postMessage; window.fed = [];
    Worker.prototype.postMessage = function (m, ...a) {
      if (m.type === "start") window.recognizer = this;
      if (m.type === "audio") fed.push(m.x.slice());
      if (m.type === "predict" && window.undecided) return this.dispatchEvent(new MessageEvent("message", { data: { type: "probs", probs: null } }));
      return post.call(this, m, ...a);
    };
    /** What is in the recording: samples, and how loud a tone is between two of them. */
    window.samples = async wav => new Int16Array(await wav.slice(44).arrayBuffer());
    window.power = (x, hz, from = 0, to = x.length) => { let a = 0, b = 0; for (let i = from; i < to; i++) { a += x[i] * Math.cos(2 * Math.PI * hz * i / 16000); b += x[i] * Math.sin(2 * Math.PI * hz * i / 16000); } return 2 * Math.hypot(a, b) / (to - from) / 32768; };
  }, readFileSync(voice).toString("base64"));
  await t.test("several pauses: exact samples and times, and nothing captured while paused", async () => {
    await studio();
    const r = await page.evaluate(async opts => {
      const stops = [], open_ = [];
      let quiet = tone(440); await run(opts); await wait(700);
      for (const hz of [880, 1320]) {
        stops.push(await session.pause()); open_.push(open()); quiet();
        const n = events.length, secret = tone(3000); await wait(600); secret(); open_.push(events.length - n, await session.pause());
        quiet = tone(hz); await session.resume(); open_.push(open()); await wait(700);
      }
      const last = events.findLast(e => e.type === "level").seconds;
      const { wav, seconds } = await session.stop(); quiet();
      const x = await samples(wav), sent = fed.flatMap(f => [...f]);
      const cut = [0, ...stops.map(s => s * 16000), x.length];
      return { stops, open_, last, seconds, n: x.length, whole: cut.every(Number.isInteger), left: open(), mics: mics.length,
        same: sent.length === x.length && sent.every((v, i) => Math.abs(v * 32768 - x[i]) <= 1), secret: power(x, 3000),
        tones: [440, 880, 1320].map((hz, i) => [0, 1, 2].map(k => power(x, hz, cut[k] + 1600, cut[k + 1] - 1600) > 0.1 ? 1 : 0).join("")) };
    }, manual);
    console.log("Pauses", r);
    assert.deepEqual(r.open_, [0, 0, null, 1, 0, 0, null, 1], "microphones open, events while paused");
    assert.equal(r.seconds, r.n / 16000); assert.ok(r.whole); assert.ok(r.same, "the recognizer heard what was recorded, once");
    assert.ok(r.stops[0] > 0.5 && r.stops[1] > r.stops[0] + 0.5 && r.last > r.stops[1] + 0.5 && r.seconds >= r.last && r.seconds < 4);
    assert.ok(r.secret < 0.01, "a tone played while paused: " + r.secret); assert.deepEqual(r.tones, ["100", "010", "001"]);
    assert.equal(r.left, 0); assert.equal(r.mics, 3);
  });
  /** The words of a run as the app shows them. */
  const shown = () => { let w = []; for (const e of events) if (e.type === "commit") w = [...w, ...e.words]; else if (e.type === "replace") w = e.words; else if (e.type === "reset") w = []; return w; };
  await t.test("words before each pause are finished, once, and later ones are in step with the recording", async () => {
    const r = await page.evaluate(async ([opts, shown]) => {
      const words = Function("return " + shown)(), at = [], had = [];
      await run(opts);
      for (let i = 0; i < 3; i++) { if (i) await session.resume(); await say(); at.push(await session.pause()); had.push(words().length); }
      const { seconds, failed } = await session.stop();
      return { at, had, seconds, failed, words: words(), nan: words().some(w => !Number.isFinite(w.start)) };
    }, [manual, shown.toString()]);
    console.log("Parts", r.at, r.had, r.words.map(w => w.text).join(" "));
    assert.equal(r.seconds, r.at[2]); assert.ok(!r.failed && !r.nan);
    const parts = [0, 1, 2].map(i => r.words.slice(i ? r.had[i - 1] : 0, r.had[i])), starts = p => p.map(w => w.start);
    parts.forEach((p, i) => {
      const from = i ? r.at[i - 1] : 0, said = p.map(w => w.text).join(" ");
      assert.match(said, /hello.*world.*test.*speech.*today/is); assert.equal(said.match(/hello/gi).length, 1);
      assert.ok(starts(p).every(s => s >= from && s < r.at[i]), `part ${i}: ${starts(p)}`);
      const today = p.find(w => /today/i.test(w.text)).start - from, first = parts[0].find(w => /today/i.test(w.text)).start;
      assert.ok(Math.abs(today - first) < 0.4, `today at ${today}, not ${first}`);
    });
  });
  await t.test("a language found after a pause is used for the parts before it too", async () => {
    const r = await page.evaluate(async shown => {
      localStorage.removeItem("tinyasr.lang"); window.undecided = true;
      const words = Function("return " + shown)();
      await run({ lang: "auto" }); await say(); const at = await session.pause(), before = events.some(e => e.type === "reset");
      window.undecided = false; await session.resume(); await say(); const { seconds } = await session.stop();
      return { at, before, seconds, first: events.find(e => e.type === "lang").lang, last: events.findLast(e => e.type === "lang").lang, resets: events.filter(e => e.type === "reset").length, words: words() };
    }, shown.toString());
    console.log("Replayed", r.first, r.last, r.at, r.words.map(w => w.text).join(" "));
    assert.ok(!r.before); assert.deepEqual([r.first, r.last, r.resets], ["uk", "en", 1]);
    for (const p of [r.words.filter(w => w.start < r.at), r.words.filter(w => w.start >= r.at)]) assert.match(p.map(w => w.text).join(" "), /^\s*hello.*world.*test.*speech.*today\W*$/is);
  });
  await t.test("a resume that fails stays paused; stopping during one frees a late microphone", async () => {
    const r = await page.evaluate(async opts => {
      const out = [], get = navigator.mediaDevices.getUserMedia, stop = tone(440);
      await run(opts); await wait(300); const at = await session.pause();
      for (const name of ["NotAllowedError", "NotFoundError"]) { navigator.mediaDevices.getUserMedia = async () => { throw new DOMException("no", name); }; out.push(await session.resume().catch(e => e.code)); }
      navigator.mediaDevices.getUserMedia = get;
      Object.defineProperty(document, "hidden", { value: true, configurable: true }); out.push(await session.resume().catch(e => e.code), open()); delete document.hidden;
      await session.resume(); await wait(300); const again = await session.pause(), old = session;
      let late; navigator.mediaDevices.getUserMedia = () => new Promise(r => { late = r; });
      const resuming = session.resume().catch(e => e.code), twice = await session.resume().catch(e => e.code), { seconds } = await session.stop();
      navigator.mediaDevices.getUserMedia = get; const before = events.length;
      await run(opts); late(await get()); out.push(await resuming, twice, open()); await wait(300);
      const { seconds: next, failed } = await session.stop(); stop();
      return { out, at, again, seconds, next, failed, errors: events.filter(e => e.type === "error").length, left: open() };
    }, manual);
    assert.deepEqual(r.out, ["mic-denied", "mic-missing", "hidden", 0, "aborted", "aborted", 1]);
    assert.ok(r.again > r.at); assert.equal(r.seconds, r.again); assert.ok(r.next > 0.2); assert.ok(!r.failed); assert.equal(r.errors, 0); assert.equal(r.left, 0);
  });
  await t.test("a resume whose microphone has already ended leaves no recognizer session, and Finish leaves no words", async () => {
    const r = await page.evaluate(async opts => {
      const probe = () => new Promise(done => { const on = e => { if (e.data.type === "probe") { recognizer.removeEventListener("message", on); done([e.data.session, e.data.words > 0]); } }; recognizer.addEventListener("message", on); recognizer.postMessage({ type: "probe" }); });
      const get = navigator.mediaDevices.getUserMedia, out = [];
      await run(opts); await say(); await session.pause(); out.push(await probe());
      navigator.mediaDevices.getUserMedia = async o => { const s = await get(o); s.getTracks().forEach(t => t.stop()); return s; };
      out.push(await session.resume().catch(e => e.code), await probe()); navigator.mediaDevices.getUserMedia = get;
      await session.stop(); out.push(await probe());
      await run(opts); await wait(300); await session.stop(); out.push(await probe());
      return out;
    }, manual);
    assert.deepEqual(r, [[false, true], "mic-missing", [false, true], [false, false], [false, false]]);
  });
  await t.test("pause and stop at once, and a lost microphone while pausing", async () => {
    const r = await page.evaluate(async opts => {
      const out = [], hush = tone(440);
      await run(opts); await wait(200); let p = session.pause(), q = session.pause(), s = session.stop(); out.push(await p, await q); const a = await s; out.push(a.failed, a === await session.stop());
      await run(opts); await wait(200); p = session.pause(); mics.at(-1).getTracks().forEach(t => { t.stop(); t.dispatchEvent(new Event("ended")); }); dispatchEvent(new Event("pagehide")); out.push(typeof await p);
      await wait(1200); await session.resume(); await wait(200); out.push(events.some(e => e.type === "error")); await session.stop(); hush();
      return { out, left: open() };
    }, manual);
    assert.deepEqual(r, { out: [null, null, false, true, "number", false], left: 0 });
    await page.evaluate(() => { Worker.prototype.postMessage = realPost; return playback.close(); }); await page.reload(); await setup();
  });
  const arabic = execFileSync("say", ["-v", "?"], {encoding:"utf8"}).includes("Majed");
  await t.test("Arabic auto with English also installed", {skip: !arabic}, async () => {
    const path = speech("ar", "Majed", "مرحبا بكم جميعا، هذا اختبار للتعرف على الكلام باللغة العربية، والطقس جميل جدا اليوم في المدينة.");
    await install("ar.tzf");
    const result = await page.evaluate(args => file(args), {data:readFileSync(path).toString("base64"), options:{lang:"auto"}});
    console.log(result);
    assert.equal(result.lang, "ar");
    assert.match(result.text, /العربية/);
  });
  await t.test("automatic length stop preserves WAV and text with shortened scratch limit", async () => {
    const source = readFileSync(root + "/engine.js","utf8");
    writeFileSync(root + "/short.js", source.replace("30 * 60 * 16000", "4 * 16000"));
    await page.evaluate(async opts => {
      window.engine = await import("./short.js");
      await run(opts);
    }, manual);
    await page.waitForFunction(() => events.some(e => e.type === "error"));
    const result = await page.evaluate(async () => ({
      size:(await session.stop()).wav.size, text:events.some(e => e.words?.length), message:events.at(-1).message
    }));
    assert.equal(result.size, 44 + 4 * 32000);
    assert.ok(result.text);
    assert.match(result.message, /limit/);
    // only recorded time counts
    const paused = await page.evaluate(async opts => {
      await run(opts); await new Promise(r => setTimeout(r, 1500)); const at = await session.pause(); await new Promise(r => setTimeout(r, 4000));
      const early = events.some(e => e.type === "error"); await session.resume(); while (!events.some(e => e.type === "error")) await new Promise(r => setTimeout(r, 50));
      return { at, early, size: (await session.stop()).wav.size };
    }, manual);
    assert.ok(paused.at < 3 && !paused.early); assert.equal(paused.size, 44 + 4 * 32000);
  });
  await t.test("manual recognition without optional models, microphone denial and silent retry", async () => {
    await page.route(/(tinylid.bin|tinypar.tpar).gz$/, r => r.abort());
    await page.reload();
    await setup();
    const result = await page.evaluate(args => file(args), {data:readFileSync(voice).toString("base64"), options:manual});
    assert.match(result.text, /hello.*world/i);
    assert.equal(await page.evaluate(async opts => {
      navigator.mediaDevices.getUserMedia = async () => { throw new DOMException("Denied","NotAllowedError"); };
      return run(opts).catch(e => e.code);
    }, manual), "mic-denied");
    await page.evaluate(async opts => {
      window.calls = [];
      window.audio = new AudioContext();
      navigator.mediaDevices.getUserMedia = async ({audio: constraints}) => {
        calls.push(constraints);
        const dst = audio.createMediaStreamDestination();
        const src = audio.createConstantSource();
        src.offset.value = 0;
        src.connect(dst);
        src.start();
        return dst.stream;
      };
      await run(opts);
    }, manual);
    await page.waitForFunction(() => events.some(e => e.type === "error"));
    const {calls, message} = await page.evaluate(() => ({calls, message:events.at(-1).message}));
    assert.equal(calls.length, 2);
    assert.equal(calls[1], true);
    assert.match(message, /No sound from microphone/);
    await page.evaluate(() => audio.close());
  });
});
