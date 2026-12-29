import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, existsSync, readFileSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { gunzipSync } from "node:zlib";
import { resolve } from "node:path";
import vm from "node:vm";
import { chromium } from "playwright-core";
import { MODELS, BASE } from "../public/packs.js";
import { staticServer } from "../serve.mjs";

mkdirSync(".cache", { recursive: true });
const model = MODELS[0], pack = ".cache/" + model.file + ".gz";
if (!existsSync(pack)) execFileSync("curl", ["-fsSL", "--retry", "2", BASE + model.file + ".gz", "-o", pack]);
assert.equal(createHash("sha256").update(readFileSync(pack)).digest("hex"), model.sha256);
const wav = resolve(".cache/voice.wav");
if (!existsSync(wav)) {
  execFileSync("say", ["-v", "Samantha", "-r", "145", "-o", ".cache/voice.aiff",
    "Hello world. This is a test of speech recognition. The weather is beautiful today."]);
  execFileSync("afconvert", ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", ".cache/voice.aiff", wav]);
}
const audio = readFileSync(wav);
function verify(words) {
  const text = words.map(w => w.text).join(" ");
  console.log(text);
  assert.match(text, /hello.*world.*test.*speech.*today/is);
}

test("plain single-thread WASM recognizes macOS speech", async () => {
  const events = [];
  const worker = vm.createContext({ TextEncoder, TextDecoder, performance, postMessage: m => events.push(m) });
  worker.self = worker;
  worker.importScripts = path => vm.runInContext(readFileSync("public/workers/" + path, "utf8"), worker);
  worker.importScripts("recognizer.js");
  const run = async data => {
    await worker.onmessage({ data });
    assert.notEqual(events.at(-1).type, "error", events.at(-1).text);
  };
  await run({ type: "init", wasm: readFileSync("public/vendor/tinyasr.wasm"),
    vad: gunzipSync(readFileSync("public/vendor/silero_vad.onnx.gz")),
    para: gunzipSync(readFileSync("public/vendor/tinypar.tpar.gz")) });
  await run({ type: "model", file: model.file, buf: gunzipSync(readFileSync(pack)) });
  const start = audio.indexOf("data") + 8;
  const x = Float32Array.from(new Int16Array(audio.buffer, audio.byteOffset + start, audio.readUInt32LE(start - 4) / 2), v => v / 32768);
  await run({ type: "file", file: model.file, lang: "en", x });
  assert.equal(events.at(-1).type, "filedone");
  verify(events.flatMap(e => e.ev || []).flatMap(e => e.words));
});

test("Chrome installs under subpath and recognizes offline with server stopped", {timeout: 90000}, async t => {
  const browser = await chromium.launch({ channel: "chrome", args: [
    "--use-fake-ui-for-media-stream", "--use-fake-device-for-media-stream",
    "--use-file-for-fake-audio-capture=" + wav
  ] });
  t.after(() => browser.close());
  const context = await browser.newContext();
  const server = staticServer();
  // Emulate Pages without isolation headers.
  server.prependListener("request", (req, res) => {
    req.url = req.url.replace(/^\/demo\//, "/");
    const write = res.writeHead;
    res.writeHead = function(status, headers = {}) {
      for (const k of Object.keys(headers)) if (k.startsWith("Cross-Origin")) delete headers[k];
      return write.call(this, status, headers);
    };
  });
  await new Promise(resolve => server.listen(0, "127.0.0.1", resolve));
  t.after(() => server.close());
  context.setDefaultTimeout(20000);
  const home = "http://127.0.0.1:" + server.address().port + "/demo/";
  await context.route(BASE + model.file + ".gz", route => route.fulfill({
    path: pack, headers: { "Access-Control-Allow-Origin": "*" }
  }));
  await context.route(BASE + MODELS[1].file + ".gz", route => route.fulfill({
    body: "truncated pack", headers: { "Access-Control-Allow-Origin": "*" }
  }));
  const first = await context.newPage();
  await first.goto(home);
  await first.waitForFunction(() => crossOriginIsolated && navigator.serviceWorker.controller);
  const failed = await first.evaluate(async file => {
    const engine = await import("./engine.js");
    const integrity = await engine.installPack(file).catch(e => e.code);
    const aborted = await engine.installPack(file, { signal: AbortSignal.abort() }).catch(e => e.code);
    return [integrity, aborted, (await engine.listPacks()).some(p => p.installed)];
  }, MODELS[1].file);
  assert.deepEqual(failed, ["integrity", "aborted", false]);
  await first.evaluate(async file => {
    const engine = await import("./engine.js");
    await engine.installPack(file);
    if (!(await engine.listPacks()).some(p => p.installed)) throw Error("Installation failed");
  }, model.file);
  await first.close();
  await context.unrouteAll();
  await new Promise(resolve => server.close(resolve));
  await context.setOffline(true);
  const page = await context.newPage();
  await page.goto(home);
  const result = await page.evaluate(async data => {
    const engine = await import("./engine.js");
    await engine.registerServiceWorker();
    const { threads } = await engine.init();
    const words = [];
    const blob = new Blob([Uint8Array.from(atob(data), c => c.charCodeAt(0))], { type: "audio/wav" });
    const result = await engine.transcribeFile(blob, { lang: "auto", onEvent: e => {
      if (e.type === "commit") words.push(...e.words);
    } });
    return { ...result, threads, words };
  }, audio.toString("base64"));
  console.log("Server stopped, Chrome offline", result.threads, "threads", result.lang, result.rtf, "RTF");
  assert.equal(result.lang, "en");
  verify(result.words);
  const live = await page.evaluate(async () => {
    const engine = await import("./engine.js");
    localStorage.setItem("tinyasr.lang", "ru");
    const events = [];
    const session = await engine.startLive({ lang: "auto", onEvent: e => events.push(e) });
    await new Promise(resolve => setTimeout(resolve, 4200));
    window.dispatchEvent(new Event("pagehide"));
    const { wav } = await session.stop();
    return { size: wav.size, interrupted: events.some(e => e.type === "error" && e.message.includes("interrupted")), recognized: events.some(e => e.words?.length), replayed: events.some(e => e.type === "reset"), detected: events.some(e => e.lang === "en" && e.p > 0) };
  });
  console.log("Offline fake microphone", live);
  assert.ok(live.size > 32000 && live.recognized && live.detected && live.replayed && live.interrupted);
});
