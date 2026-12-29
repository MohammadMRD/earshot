import test from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { existsSync, readFileSync, mkdirSync, cpSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { createServer } from "node:http";
import { gunzipSync } from "node:zlib";
import { chromium } from "playwright-core";
import { BASE, MODELS, MODEL_OF, code } from "../public/packs.js";

test("every supported tinylid label maps to a valid decoder", () => {
  const wasm = new WebAssembly.Module(readFileSync("public/vendor/tinyasr.wasm"));
  const x = new WebAssembly.Instance(wasm, {env:{now:()=>0}}).exports;
  const bytes = gunzipSync(readFileSync("public/vendor/tinylid.bin.gz"));
  const p = x.tinylid_alloc(bytes.length);
  new Uint8Array(x.memory.buffer).set(bytes, p);
  const h = x.tinylid_load(p, bytes.length);
  const count = x.tinylid_num_languages(h);
  assert.ok(count > 60);
  for (let i = 0; i < count; i++) {
    const tag = Buffer.from(x.memory.buffer, x.tinylid_language(h,i), 32).toString().split("\0")[0];
    if (["ca", "ne", "sw", "tl", "other"].includes(tag)) continue;
    const model = MODELS[MODEL_OF[tag]];
    assert.ok(model && model.langs.includes(code(model.file,tag)), tag);
  }
  console.log(count, "tinylid labels checked");
});

test("Chrome downloads, revisions, uncontrolled tabs, waiting update and offline restart", {timeout:120000}, async t => {
  const root = mkdtempSync(tmpdir() + "/tiny-storage-");
  const shell = ["index.html","engine.js","packs.js","workers/recognizer.js","workers/lid.js",
    "workers/threads.js","vendor/tinyasr.wasm","vendor/tinyasr-relaxed.wasm","vendor/silero_vad.onnx.gz",
    "vendor/tinylid.bin.gz","vendor/tinypar.tpar.gz"];
  for (const name of ["vendor","workers","engine.js","packs.js"]) cpSync("public/" + name, root + "/" + name, {recursive:true});
  writeFileSync(root + "/index.html", `<!doctype html><script type=module>
    import * as engine from "./engine.js";
    window.engine = engine;
    window.ready = await engine.registerServiceWorker();
  </script>`);
  function release(version) {
    writeFileSync(root + "/sw.js", `
      const name = "test-${version}";
      self.oninstall = e => e.waitUntil(caches.open(name).then(c => c.addAll(${JSON.stringify(shell)})));
      self.onfetch = e => {
        if (e.request.url.startsWith(self.registration.scope))
          e.respondWith(caches.open(name).then(c => c.match(e.request)));
      };
      self.onmessage = e => e.ports[0].postMessage(name);
    `);
  }
  release(1);
  const file = MODELS[0].file;
  const path = ".cache/" + file + ".gz";
  mkdirSync(".cache", {recursive:true});
  if (!existsSync(path)) execFileSync("curl", ["-fsSL", "--retry","2",BASE + file + ".gz","-o",path]);
  const data = readFileSync(path);
  let mode = "http";
  writeFileSync(root + "/packs.js", readFileSync(root + "/packs.js","utf8").replace(BASE, "/models/"));
  const server = createServer((req,res) => {
    if (req.url.startsWith("/models/")) {
      if (mode === "http") return res.writeHead(503).end();
      if (mode === "aborted") {
        res.write(data.subarray(0, 16384));
        setTimeout(() => res.end(data.subarray(16384)), 300);
        return;
      }
      const body = Buffer.from(data);
      if (mode === "integrity") body[100] ^= 1;
      return res.end(body);
    }
    try {
      res.setHeader("Content-Type", req.url.endsWith(".js") ? "text/javascript" : "text/html");
      res.setHeader("Cache-Control", "no-store");
      res.end(readFileSync(root + req.url.replace(/^\/demo/,"")));
    } catch { res.writeHead(404).end(); }
  });
  await new Promise(r => server.listen(0,"127.0.0.1",r));
  let context;
  t.after(async () => {
    await context?.close();
    server.close();
    rmSync(root, {recursive:true,force:true});
  });
  const home = "http://127.0.0.1:" + server.address().port + "/demo/index.html";
  const launch = () => chromium.launchPersistentContext(root + "/profile", {channel:"chrome", headless:true});
  context = await launch();
  const page = await context.newPage();
  page.setDefaultTimeout(15000);
  await page.goto(home);
  await page.waitForFunction(() => window.ready?.controlled);
  for (mode of ["http","aborted","integrity","quota","success"]) {
    const result = await page.evaluate(async ({file,mode}) => {
      const abort = new AbortController();
      let done = 0;
      const put = Cache.prototype.put;
      if (mode === "quota") Cache.prototype.put = async () => { throw new DOMException("Full","QuotaExceededError"); };
      const status = await engine.installPack(file, {
        signal:abort.signal, onProgress(n) { done = n; if (mode === "aborted") abort.abort(); }
      }).then(() => "success", e => e.code);
      Cache.prototype.put = put;
      return { status, done, installed:(await engine.listPacks())[0].installed };
    }, {file,mode});
    console.log(result);
    assert.equal(result.status,mode);
    assert.equal(result.installed,mode === "success");
    if (mode === "aborted") assert.ok(result.done > 0 && result.done < data.length);
    if (mode === "integrity") assert.equal(result.done,data.length);
  }

  // Changing the expected digest must not invalidate previously verified audio models.
  const survives = await page.evaluate(async file => {
    const {MODELS} = await import("./packs.js");
    const model = MODELS[0], saved = model.sha256;
    const cache = await caches.open((await caches.keys()).find(k => k.startsWith("tinyasr-packs:")));
    const [current] = await cache.keys();
    const legacy = new URL("packs/" + saved, location.href);
    await cache.put(legacy, await cache.match(current));
    await cache.delete(current);
    model.sha256 = "0".repeat(64);
    const status = await engine.installPack(file).catch(e => e.code);
    const installed = (await engine.listPacks())[0].installed;
    model.sha256 = saved;
    await engine.installPack(file);
    const keys = await cache.keys();
    return { status, installed, migrated: keys.length === 1 && keys[0].url === current.url };
  }, file);
  assert.deepEqual(survives, {status:"integrity", installed:true, migrated:true});
  release(2);
  await page.evaluate(async () => (await navigator.serviceWorker.ready).update().then(() => true));
  await page.waitForFunction(async () => !!(await navigator.serviceWorker.ready).waiting);
  const bypass = await context.newPage();
  const cdp = await context.newCDPSession(bypass);
  await cdp.send("Network.enable");
  await cdp.send("Network.setBypassServiceWorker", {bypass:true});
  let navigations = 0;
  bypass.on("framenavigated", () => navigations++);
  await bypass.goto(home);
  await bypass.waitForFunction(() => !!window.ready, null, {timeout:5000});
  await bypass.waitForTimeout(500);
  assert.ok(navigations <= 2);
  console.log("Waiting update, bypass navigations", navigations);
  await bypass.close();
  await page.close();
  const probe = await context.newPage();
  const version = page => page.evaluate(() => new Promise(resolve => {
    const channel = new MessageChannel();
    channel.port1.onmessage = e => resolve(e.data);
    navigator.serviceWorker.controller.postMessage("version", [channel.port2]);
  }));
  await probe.goto(home);
  await probe.waitForFunction(() => window.ready?.controlled);
  assert.equal(await version(probe), "test-2");
  await context.close();
  await new Promise(r => server.close(r));
  context = await launch();
  const offline = await context.newPage();
  await context.setOffline(true);
  await offline.goto(home);
  await offline.waitForFunction(() => window.ready?.controlled);
  assert.equal(await version(offline), "test-2");
  if (!existsSync(".cache/restart.wav")) {
    execFileSync("say", ["-v","Samantha","-o",".cache/restart.aiff","Hello world. This is a test of speech recognition."]);
    execFileSync("afconvert", ["-f","WAVE","-d","LEI16@16000","-c","1",".cache/restart.aiff",".cache/restart.wav"]);
  }
  const result = await offline.evaluate(async ({file,data}) => {
    const installed = (await engine.listPacks())[0].installed;
    const {threads} = await engine.init();
    const blob = new Blob([Uint8Array.from(atob(data), c => c.charCodeAt(0))]);
    const words = [];
    await engine.transcribeFile(blob, {lang:"auto", onEvent:e => {
      if (e.type === "commit") words.push(...e.words);
    }});
    if (!/hello.*world/i.test(words.map(w => w.text).join(" "))) throw Error("Offline speech failed");
    await engine.removePack(file);
    return { installed, threads, removed:!(await engine.listPacks())[0].installed };
  }, {file,data:readFileSync(".cache/restart.wav").toString("base64")});
  console.log("Restart offline", result);
  assert.deepEqual(result, {installed:true, threads:1, removed:true});
});
