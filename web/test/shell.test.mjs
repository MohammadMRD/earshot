import test from "node:test";
import assert from "node:assert/strict";
import { cpSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { gzipSync } from "node:zlib";
import { tmpdir } from "node:os";
import { stampServiceWorker } from "../precache.mjs";
import { chromium, host, installFirst, launch, mic, servePack, status, voice } from "./app.mjs";

function copy(t) {
  const dir = mkdtempSync(tmpdir() + "/earshot-");
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  cpSync("dist", dir, { recursive: true });
  return dir;
}

test("the service worker lists every built file and hashes their contents", t => {
  const dir = copy(t), files = readdirSync("dist", { recursive: true, withFileTypes: true }).filter(f => f.isFile()).length;
  const sw = () => readFileSync(dir + "/sw.js", "utf8"), built = sw();
  const one = stampServiceWorker(dir);
  assert.equal(one.files.length, files - 1);
  assert.equal(sw(), built, "stamping again changes nothing");
  writeFileSync(dir + "/engine.js", readFileSync(dir + "/engine.js", "utf8") + "\n");
  const two = stampServiceWorker(dir);
  writeFileSync(dir + "/sw.js", sw() + "\n// changed\n");
  const three = stampServiceWorker(dir);
  assert.equal(new Set([one.version, two.version, three.version]).size, 3, "a changed file or worker changes the version");
});

// A controlled static host for activation timing, compressed responses and HTTP 200 deployment fallbacks.
async function testHost(t, dir, intercept) {
  const server = createServer(async (req, res) => {
    const path = new URL(req.url, "http://localhost").pathname;
    if (await intercept(path, res)) return;
    if (path === "/probe") return res.end("<title>Probe</title>");
    const file = path === "/" ? "/index.html" : path;
    try {
      res.setHeader("Content-Type", file.endsWith(".js") ? "text/javascript" : file.endsWith(".html") ? "text/html" : "application/octet-stream");
      const data = readFileSync(dir + file);
      res.setHeader("Content-Encoding", "gzip");
      res.end(file.endsWith(".gz") ? data : gzipSync(data));
    } catch { res.writeHead(404).end(); }
  });
  await new Promise(resolve => server.listen(0, "127.0.0.1", resolve));
  t.after(() => new Promise(resolve => { server.close(resolve); server.closeAllConnections(); }));
  return `http://127.0.0.1:${server.address().port}/`;
}

test("HTTP 200 fallback rejects a first shell at either entry point and rejects a corrupt update", { timeout: 30000 }, async t => {
  const dir = copy(t);
  let corrupt;
  const home = await testHost(t, dir, (path, res) => {
    if (path !== corrupt) return;
    res.writeHead(200, { "Content-Type": "text/html" }).end("<title>Wrong deployment</title>");
    return true;
  });
  const browser = await launch();
  t.after(() => browser.close());
  for (corrupt of ["/", "/index.html", null]) {
    const context = await browser.newContext();
    const page = await context.newPage();
    await page.goto(home + "probe");
    const install = () => page.evaluate(async () => {
      const reg = await navigator.serviceWorker.register("./sw.js", { updateViaCache: "none" });
      const worker = reg.installing || reg.waiting || reg.active;
      if (!worker) return "redundant";
      return new Promise(resolve => {
        function changed() {
          if (["activated", "redundant"].includes(worker.state)) resolve(worker.state);
        }
        worker.addEventListener("statechange", changed);
        changed();
      });
    });
    if (corrupt) {
      assert.equal(await install(), "redundant", corrupt);
      const cached = await page.evaluate(async () => {
        const files = [];
        for (const name of await caches.keys()) files.push(...await (await caches.open(name)).keys());
        return files.length;
      });
      assert.equal(cached, 0, "failed shell has no partial entries");
    } else {
      assert.equal(await install(), "activated", "compressed shell and decoded gzip vendor assets pass");
      const old = await page.evaluate(async () => (await fetch("./index.html")).text());
      writeFileSync(dir + "/index.html", old.replace("<title>", "<title>Updated "));
      stampServiceWorker(dir);
      corrupt = "/engine.js";
      const outcome = await page.evaluate(async () => {
        const reg = await navigator.serviceWorker.ready;
        const result = new Promise(resolve => reg.addEventListener("updatefound", () => {
          const worker = reg.installing;
          worker.addEventListener("statechange", () => {
            if (["installed", "redundant"].includes(worker.state)) resolve(worker.state);
          });
        }, { once: true }));
        await reg.update();
        return result;
      });
      assert.equal(outcome, "redundant");
      assert.equal(await page.evaluate(async () => (await fetch("./")).text()), old);
    }
    await context.close();
  }
});

test("slow first registration resolves only in the document after the isolation reload", { timeout: 30000 }, async t => {
  const dir = copy(t);
  writeFileSync(dir + "/index.html", '<!doctype html><script type="module" src="./probe.js"></script>');
  writeFileSync(dir + "/probe.js", `
    import { registerServiceWorker } from "./engine.js";
    const visit = Number(sessionStorage.visit || 0) + 1;
    sessionStorage.visit = visit;
    registerServiceWorker().then(({ controlled }) => {
      sessionStorage.resolved = (sessionStorage.resolved || "") + visit;
      document.title = controlled ? "Controlled" : "Uncontrolled";
    });
  `);
  stampServiceWorker(dir);
  const started = Promise.withResolvers(), release = Promise.withResolvers();
  const home = await testHost(t, dir, async path => {
    if (path === "/sw.js") { started.resolve(); await release.promise; }
  });
  const browser = await launch();
  t.after(() => { release.resolve(); return browser.close(); });
  const context = await browser.newContext();
  const page = await context.newPage();
  await page.goto(home);
  await started.promise;
  assert.equal(await page.evaluate(() => sessionStorage.resolved), undefined);
  release.resolve();
  await page.waitForFunction(() => document.title === "Controlled");
  assert.deepEqual(await page.evaluate(() => [sessionStorage.visit, sessionStorage.resolved, crossOriginIsolated]), ["2", "2", true]);

  const bypass = await context.newPage();
  const cdp = await context.newCDPSession(bypass);
  await cdp.send("Network.enable");
  await cdp.send("Network.setBypassServiceWorker", { bypass: true });
  await bypass.goto(home);
  await bypass.waitForFunction(() => document.title === "Uncontrolled");
  assert.deepEqual(await bypass.evaluate(async () => {
    const { init } = await import("./engine.js");
    return [sessionStorage.visit, sessionStorage.resolved, (await init()).threads];
  }), ["2", "2", 1]);
});

test("Vary headers, other pages in scope, and a browser restart with the server gone", { timeout: 90000 }, async t => {
  const dir = copy(t), profile = mkdtempSync(tmpdir() + "/earshot-profile-");
  let context;
  // also when a step fails: an open browser would keep the test process alive, and its files in use
  t.after(async () => { await context?.close(); rmSync(profile, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 }); });
  mkdirSync(dir + "/docs");
  writeFileSync(dir + "/docs/page.html", "<!doctype html><title>Docs</title><p>another page</p>");
  const h = await host(t, { root: dir, headers: { Vary: "Accept, Accept-Encoding" } });
  const open = () => chromium.launchPersistentContext(profile, { channel: "chrome", args: mic });
  context = await open(); let page = await context.newPage();
  context.setDefaultTimeout(20000);
  await servePack(context);
  await page.goto(h.home);
  await installFirst(page);
  assert.ok(await page.evaluate(() => crossOriginIsolated));

  await page.goto(h.home + "docs/page.html");
  assert.equal(await page.title(), "Docs");
  assert.ok(await page.evaluate(() => crossOriginIsolated), "network answers get the isolation headers too");
  assert.equal(await page.evaluate(async () => (await fetch("../nothing-here")).status), 404);
  await context.close();
  await h.stop();

  context = await open(); page = await context.newPage();
  context.setDefaultTimeout(20000);
  const errors = [];
  page.on("requestfailed", r => errors.push(r.url())); page.on("pageerror", e => errors.push(e.message));
  await page.goto(h.home + "?source=pwa");
  await status(page, "Ready for offline use");
  await page.setInputFiles("#file", voice);
  await page.waitForSelector(".w");
  assert.match(await page.innerText(".words"), /hello.*world.*test.*speech.*today/is);
  assert.deepEqual(errors, []);
  await assert.rejects(page.goto(h.home + "docs/page.html"), /ERR_/, "an uncached page is not replaced by the app");
});

test("a new build installs whole, waits for old tabs, and keeps the packs", { timeout: 90000 }, async t => {
  const v1 = copy(t), v2 = copy(t), broken = copy(t);
  const publish = (dir, title) => { writeFileSync(dir + "/index.html", readFileSync(dir + "/index.html", "utf8").replace(/<title>.*?<\/title>/, `<title>${title}</title>`)); return stampServiceWorker(dir).version; };
  const old = publish(v1, "one"), next = publish(v2, "two"), bad = publish(broken, "broken");
  rmSync(broken + "/manifest.webmanifest");
  const h = await host(t, { root: v1 }), browser = await launch();
  t.after(() => browser.close());
  const context = await browser.newContext();
  context.setDefaultTimeout(20000);
  await servePack(context);
  let page = await context.newPage();
  await page.goto(h.home);
  await installFirst(page);
  const shells = () => page.evaluate(async () => (await caches.keys()).filter(k => k.startsWith("tinyasr-shell")).map(k => k.split(":").pop()));
  const update = () => page.evaluate(async () => {
    const reg = await navigator.serviceWorker.getRegistration();
    await reg.update().catch(() => {});
    const w = reg.installing;
    if (w) await new Promise(r => { w.onstatechange = () => (w.state === "installed" || w.state === "redundant") && r(); });
    return !!reg.waiting;
  });
  // Chrome checks for updates by itself after a page load, and update() joins a check that is under way. That one may
  // still be about the build before, so ask until this build was tried. Its first try counts: it leaves a cache.
  const offer = async version => { for (;;) { const waiting = await update(); if ((await shells()).includes(version)) return waiting; } };
  h.root = broken;
  assert.equal(await offer(bad), false, "a build with a missing file is refused");
  await page.reload(); await status(page, "Ready for offline use");
  assert.equal(await page.title(), "one");

  h.root = v2;
  assert.equal(await offer(next), true);
  await page.reload(); await status(page, "Ready for offline use");
  assert.equal(await page.title(), "one", "the open tab stays on its own build");
  await page.goto("about:blank"); await page.close();

  await new Promise(r => setTimeout(r, 1000));
  page = await context.newPage();
  await page.goto(h.home);
  await status(page, "Ready for offline use");  // the pack is still installed
  assert.equal(await page.title(), "two");
  assert.deepEqual(await shells(), [next]);
  assert.notEqual(old, next);
});
