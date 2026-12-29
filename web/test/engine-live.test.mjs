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
