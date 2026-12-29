import test from "node:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { host, launch, model, packUrl } from "./app.mjs";

test("pack mutations serialize across tabs and notify only after commit", { timeout: 30000 }, async t => {
  const h = await host(t, { root: "dist" }), browser = await launch();
  t.after(() => browser.close());
  const bytes = Buffer.from("a verified fixture"), hash = createHash("sha256").update(bytes).digest("hex");
  for (const fallback of [false, true]) {
    const context = await browser.newContext();
    context.setDefaultTimeout(5000);
    await context.route(packUrl, route => route.fulfill({ body: bytes, headers: { "Access-Control-Allow-Origin": "*" } }));
    const first = await context.newPage(), second = await context.newPage();
    for (const page of [first, second]) {
      await page.goto(h.home + "licenses.txt");
      await page.evaluate(async ({ size, hash, fallback }) => {
        if (fallback) Object.defineProperty(navigator, "locks", { value: undefined });
        window.engine = await import("./engine.js");
        const { MODELS } = await import("./packs.js");
        Object.assign(MODELS[0], { bytes: size, sha256: hash });
        window.file = MODELS[0].file;
        window.messages = [];
        window.channel = new BroadcastChannel("tinyasr-packs");
        channel.onmessage = event => messages.push(event.data);

        // Acknowledge actual lock contention before allowing the other tab's write to finish.
        if (fallback) {
          const open = indexedDB.open.bind(indexedDB);
          indexedDB.open = (...args) => {
            const request = open(...args);
            request.addEventListener("blocked", () => { window.blocked = true; });
            return request;
          };
        }
        window.waiting = async () => fallback ? window.blocked : (await navigator.locks.query()).pending.some(lock => lock.name.includes(file));
      }, { size: bytes.length, hash, fallback });
    }
    await first.evaluate(() => {
      const put = Cache.prototype.put;
      Cache.prototype.put = async function (...args) {
        await put.apply(this, args);
        await new Promise(resolve => { window.finishPut = resolve; });
      };
      window.ctrl = new AbortController();
      window.result = engine.installPack(file, { signal: ctrl.signal }).then(() => "installed", e => e.code);
    });
    await first.waitForFunction(() => !!window.finishPut);
    await second.evaluate(() => {
      window.ctrl = new AbortController();
      window.result = engine.installPack(file, { signal: ctrl.signal }).then(() => "installed", e => e.code);
    });
    await second.waitForFunction(() => waiting());
    assert.equal(await second.evaluate(() => { ctrl.abort(); return result; }), "aborted");
    await second.evaluate(() => { window.blocked = false; window.result = engine.installPack(file); });
    // The fallback may still be unwinding its cancelled IDB request. The successful contender
    // must finish only after the first tab rolls its uncommitted put back.
    await first.evaluate(() => { ctrl.abort(); finishPut(); });
    assert.equal(await first.evaluate(() => result), "aborted");
    await second.evaluate(() => result);
    assert.ok(await first.evaluate(async () => (await engine.listPacks()).find(p => p.file === file).installed));
    await first.waitForFunction(() => messages.length === 1);

    await first.evaluate(() => {
      const del = Cache.prototype.delete;
      Cache.prototype.delete = async function (...args) {
        await new Promise(resolve => { window.finishDelete = resolve; });
        return del.apply(this, args);
      };
      window.result = engine.removePack(file);
    });
    await first.waitForFunction(() => !!window.finishDelete);
    await second.evaluate(() => { window.blocked = false; window.result = engine.installPack(file); });
    await second.waitForFunction(() => waiting());
    await first.evaluate(() => finishDelete());
    await second.evaluate(() => result);
    await first.waitForFunction(() => messages.length === 3);
    await second.waitForFunction(() => messages.length === 3);
    assert.deepEqual(await second.evaluate(() => messages), Array(3).fill({ type: "packs" }));
    assert.ok(await second.evaluate(async f => (await engine.listPacks()).find(p => p.file === f).installed, model.file));
    await context.close();
  }
});
