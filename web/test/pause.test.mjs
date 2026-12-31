// Pausing a recording, in the built app with the real engine and a simulated microphone.
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { host, installFirst, launch, servePack, status, voice } from "./app.mjs";

const text = (page, s) => page.locator(s).innerText();
const flat = s => s.replace(/\s+/g, " ").trim();
const mode = (page, m) => page.waitForFunction(m => document.querySelector("#rec")?.dataset.mode === m, m);
const names = page => page.evaluate(() => ["#rec", "#side"].map(s => document.querySelector(s)?.getAttribute("aria-label")));
const clock = async page => { const [m, s] = (await text(page, "#clock")).split(":"); return 60 * m + +s; };
const seconds = t => { const [m, s] = t.split(":"); return 60 * m + +s; };
const gaps = page => page.locator(".gap").allInnerTexts();
/** The words on the page, without the lines between them. */
const words = async page => flat(await page.evaluate(() => { const p = document.querySelector(".words").cloneNode(true); p.querySelectorAll(".gap").forEach(g => g.replaceWith(" ")); return p.textContent; }));
const said = s => flat(s.words.map(w => w.text).join(" "));
const stored = page => page.evaluate(() => new Promise(done => {
  const q = indexedDB.open("earshot", 1);
  q.onsuccess = () => { const all = q.result.transaction("sessions").objectStore("sessions").getAll(); all.onsuccess = () => { q.result.close(); done(all.result); }; };
}));
// a few seconds of speech: the recognizer may take back a shorter guess, at Stop too
const hear = async (page, n = 8) => page.waitForFunction(n => document.querySelector(".open, .tail")?.innerText.split(" ").length >= n, n);
const hide = (page, hidden) => page.evaluate(hidden => { if (hidden) Object.defineProperty(document, "hidden", { value: true, configurable: true }); else delete document.hidden; document.dispatchEvent(new Event("visibilitychange")); }, hidden);
/** mics(): how many microphones are open. window.ask replaces the answer to the next requests. */
const watch = () => {
  const m = navigator.mediaDevices, real = m.getUserMedia.bind(m), all = []; window.asked = 0;
  window.device = async o => { const s = await real(o); all.push(s); return s; };
  m.getUserMedia = o => { window.asked++; return (window.ask ?? window.device)(o); };
  window.mics = () => all.filter(s => s.getTracks().some(t => t.readyState === "live")).length;
};
const mics = page => page.evaluate(() => window.mics());

test("pausing a recording", { timeout: 200000, concurrency: 3 }, async t => {
  const h = await host(t, { root: "dist" }), browser = await launch();
  t.after(() => browser.close());
  const flows = [], flow = (...a) => flows.push(t.test(...a));
  async function tab(context) {
    const page = await context.newPage();
    page.on("pageerror", e => assert.fail("page error: " + e.message));
    page.on("console", m => { if (/Content Security Policy/.test(m.text())) assert.fail(m.text()); });
    page.on("dialog", d => d.accept());
    await page.goto(h.home);
    return page;
  }
  async function open(o = {}) {
    const context = await browser.newContext({ viewport: { width: 390, height: 844 }, permissions: ["clipboard-read", "clipboard-write", "microphone"], ...o });
    context.setDefaultTimeout(20000);
    await context.addInitScript(watch); await servePack(context);
    const page = await tab(context); await installFirst(page); return page;
  }
  const record = async page => { await page.click("#rec"); await mode(page, "live"); };
  const pause = async page => { await page.click("#side"); await mode(page, "paused"); };

  flow("pause, resume, finish: the keys, the clock, the lines, and what is copied, saved, searched and played", async () => {
    const page = await open(), place = () => page.evaluate(() => ["#rec", "#rec-label"].map(s => { const r = document.querySelector(s).getBoundingClientRect(); return [Math.round(r.x + r.width / 2), Math.round(r.y + r.height / 2)]; }).join(";"));
    assert.deepEqual(await names(page), ["Record", undefined]);
    await record(page); assert.deepEqual(await names(page), ["Stop recording", "Pause recording"]); await status(page, "Recording"); await hear(page);
    await page.waitForTimeout(700); const at = await place(), marks = [];
    for (const n of [1, 2]) {
      await pause(page); await status(page, "Paused");
      assert.deepEqual(await names(page), ["Resume recording", "Finish recording"]); assert.match(await text(page, "#rec-label"), /^Resume\s+\d:\d\d$/);
      assert.equal(await mics(page), 0, "the microphone is free"); assert.equal(await page.getAttribute("canvas", "data-mode"), "idle"); assert.equal(await page.locator(".caret, .open, .tail").count(), 0);
      const before = await words(page), time = await clock(page); marks.push(`Paused at ${await text(page, "#clock")}`); assert.deepEqual(await gaps(page), marks);
      await page.waitForTimeout(1600); assert.equal(await clock(page), time, "time stands still"); assert.equal(await words(page), before); assert.equal(await place(), at, "nothing moves");
      const [s] = await stored(page); assert.equal(said(s), before, "stored"); assert.equal(s.pauses.length, n); assert.equal(s.seconds, s.pauses.at(-1)); assert.equal(Math.floor(s.seconds), time);
      await page.click("#rec"); await mode(page, "live"); assert.equal(await mics(page), 1); assert.ok(await clock(page) - time <= 1, "goes on from there"); await hear(page); await page.waitForTimeout(1200);
      assert.ok((await words(page)).startsWith(before)); assert.deepEqual(await gaps(page), marks); assert.equal((await stored(page))[0].seconds, null);
    }
    await page.click("#rec"); await mode(page, "idle"); assert.deepEqual(await names(page), ["Record", undefined]); assert.equal(flat(await text(page, "#rec-label")), "Record"); await status(page, "Ready for offline use");
    assert.deepEqual(await gaps(page), marks); const all = await words(page); await page.waitForTimeout(300);
    const [s] = await stored(page); assert.equal(said(s), all); assert.ok(s.seconds > s.pauses[1] && s.pauses[1] > s.pauses[0]);
    for (const [i, p] of s.pauses.entries()) {  // each line is between the words of its time
      const [prev, next] = await page.locator(".gap").nth(i).evaluate(g => { const w = [...document.querySelectorAll(".w")], n = w.findIndex(x => g.compareDocumentPosition(x) & Node.DOCUMENT_POSITION_FOLLOWING); return [w[n - 1], w[n]].map(x => +x.dataset.i); });
      assert.ok(s.words[prev].start < p && s.words[next].start >= p);
    }
    await page.click("#copy"); await page.waitForSelector("#copy[aria-label=Copied]"); const copied = await page.evaluate(() => navigator.clipboard.readText()); assert.equal(flat(copied), all); assert.doesNotMatch(copied, /Paused/);
    await page.evaluate(() => getSelection().selectAllChildren(document.querySelector(".words"))); assert.doesNotMatch(await page.evaluate(() => { document.execCommand("copy"); return navigator.clipboard.readText(); }), /Paused/); await page.evaluate(() => getSelection().removeAllRanges());
    const menu = async item => { await page.click("main [data-more]"); const [d] = await Promise.all([page.waitForEvent("download"), page.click(`[role=menuitem]:has-text("${item}")`)]); return readFileSync(await d.path()); };
    assert.equal(flat((await menu("Save text")).toString()), all); assert.equal(((await menu("Save recording")).length - 44) / 32000, s.seconds, "one recording of the recorded time");
    const last = s.words.length - 1; await page.locator(`.w[data-i="${last}"]`).click(); await page.waitForSelector(`.w[data-i="${last}"][data-now]`);  // plays from its time
    await page.click("#open-history"); assert.doesNotMatch(await text(page, "#history li"), /Paused/); await page.fill("#find", "paused at"); await page.waitForSelector("text=Nothing matches.");
    await page.reload(); await page.waitForSelector(".words"); assert.deepEqual(await gaps(page), marks, "after a reload"); assert.equal(await words(page), all);
    await page.click("#rec"); await mode(page, "live"); await page.waitForTimeout(400); await page.click("#rec"); await mode(page, "idle"); assert.deepEqual(await gaps(page), [], "a new transcript");
    await page.context().close();
  });

  flow("a page that is reloaded, closed or crashes while paused keeps the text as a normal transcript", async () => {
    const b = await open();
    for (const how of ["reload", "close", "crash"]) {
      const a = await tab(b.context()); await a.waitForSelector("#rec"); await status(a, "Ready for offline use"); await record(a); await hear(a); await pause(a); const before = await words(a); assert.ok(before);
      await b.click("#open-history"); await b.waitForSelector("#history li >> text=Recording");
      await b.click("#history li [data-more]"); await b.waitForSelector("[role=menuitem][data-disabled]:has-text('Delete')"); await b.keyboard.press("Escape");  // not from another tab
      if (how === "reload") { await a.reload(); await a.waitForSelector(".words"); assert.equal(await words(a), before); assert.deepEqual(await names(a), ["Record", undefined]); }
      if (how === "close") await a.close({ runBeforeUnload: true });
      if (how === "crash") { await a.waitForTimeout(200); a.goto("chrome://crash").catch(() => {}); await a.waitForEvent("crash"); }
      await b.waitForSelector("#history li .text-destructive", { state: "detached" }); const all = await stored(b); assert.equal(all.length, 1); assert.equal(said(all[0]), before, how); assert.ok(all[0].seconds > 0);
      await b.click("#history li button >> nth=0"); await b.waitForSelector(".words"); assert.equal(await words(b), before); assert.deepEqual(await gaps(b), [], "nothing came after it");
      await b.click("main [data-more]"); await b.click("[role=menuitem]:has-text('Delete')"); await b.click("#confirm-delete"); await b.waitForSelector("#empty"); await b.click("[aria-label=Dismiss]"); if (how === "reload") await a.close();
    }
    await b.context().close();
  });

  flow("hidden while paused it stays paused, and paused counts as recording", async () => {
    const page = await open(); await page.setInputFiles("#file", voice); await page.waitForSelector(".w"); await mode(page, "idle");
    await record(page); await hear(page); await pause(page); const before = await words(page);
    await hide(page, true); await page.waitForTimeout(500); await hide(page, false); await page.waitForTimeout(500);
    assert.equal(await page.getAttribute("#rec", "data-mode"), "paused"); assert.equal(await page.locator(".notice").count(), 0); assert.equal(await words(page), before);
    await page.setInputFiles("#file", voice); await page.waitForSelector("text=Finish the current transcription first"); assert.equal(await page.getAttribute("#rec", "data-mode"), "paused");
    assert.equal(await page.locator("#new").count(), 0); assert.ok(await page.evaluate(() => !dispatchEvent(new Event("beforeunload", { cancelable: true }))), "asks before leaving");
    await page.click("#open-history"); assert.ok(await page.isDisabled("#history li:has-text('voice.wav') button:not([data-more])")); assert.match(await text(page, "#history li >> nth=0"), /Paused/); await page.click("#history li [data-more] >> nth=0"); await page.waitForSelector("[role=menuitem][data-disabled]:has-text('Delete')"); await page.keyboard.press("Escape"); await page.waitForSelector("[role=menu]", { state: "detached" }); await page.keyboard.press("Escape"); await page.waitForSelector("[role=dialog]", { state: "detached" });
    // its language can be removed meanwhile; it is still in memory
    await page.evaluate(async () => { for (const n of await caches.keys()) if (n.startsWith("tinyasr-packs:")) await caches.delete(n); document.dispatchEvent(new Event("visibilitychange")); });
    await page.click("#rec"); await mode(page, "live"); await hear(page);
    await hide(page, true); await page.waitForSelector("#first-download"); await hide(page, false); assert.match(await text(page, ".notice"), /no longer in view/); assert.ok((await words(page)).startsWith(before)); assert.equal((await gaps(page)).length, 1); assert.equal(await mics(page), 0);
    await page.context().close();
  });

  flow("a resume that fails says why, loses nothing, and can be tried again or finished", async () => {
    const page = await open(); await record(page); await hear(page); await pause(page); const before = await words(page), time = await clock(page);
    for (const [name, message] of [["NotAllowedError", /blocked.*press Resume/], ["NotFoundError", /No microphone found.*press Resume/], ["NotReadableError", /Close other apps.*press Resume/]]) {
      await page.evaluate(name => { window.ask = () => Promise.reject(new DOMException("no", name)); }, name); await page.click("#rec"); await page.waitForSelector(".notice"); await mode(page, "paused");
      assert.match(await text(page, ".notice"), message); assert.equal(await words(page), before); assert.equal(await clock(page), time); assert.equal(await mics(page), 0); assert.equal(said((await stored(page))[0]), before);
    }
    await page.evaluate(() => { window.ask = null; }); await page.click("#rec"); await mode(page, "live"); assert.equal(await page.locator(".notice").count(), 0); await hear(page); await pause(page); assert.equal((await gaps(page)).length, 2);
    await page.evaluate(() => { window.ask = () => Promise.reject(new DOMException("no", "NotAllowedError")); }); await page.click("#rec"); await page.waitForSelector(".notice"); await mode(page, "paused");
    const all = await words(page); await page.click("#side"); await mode(page, "idle"); assert.equal(await words(page), all); assert.ok(await page.isVisible("#play")); assert.equal((await gaps(page)).length, 1, "the last one has nothing after it");
    await page.context().close();
  });

  flow("fast presses, and a finish while the microphone is still being asked for", async () => {
    const page = await open(); await record(page); await hear(page);
    await page.dblclick("#side"); await mode(page, "paused"); await page.waitForTimeout(500); assert.equal(await page.getAttribute("#rec", "data-mode"), "paused", "a double click only pauses");
    // every press at once, in each state: one of them counts
    const rush = ids => page.evaluate(ids => { for (const id of ids) document.getElementById(id)?.click(); }, ids);
    await rush(["rec", "rec", "rec"]); await mode(page, "live"); await page.waitForTimeout(300); assert.equal(await mics(page), 1);
    await rush(["side", "side", "rec", "side"]); await mode(page, "paused"); await page.waitForTimeout(500); assert.equal(await page.getAttribute("#rec", "data-mode"), "paused"); assert.equal(await mics(page), 0);
    const before = await words(page), n = await page.evaluate(() => window.asked);
    await page.evaluate(() => { window.ask = o => new Promise(r => { window.late = () => window.device(o).then(r); }); });
    await rush(["rec", "side", "side", "rec"]); await mode(page, "idle"); assert.equal(await words(page), before); assert.equal(await page.evaluate(() => window.asked), n + 1);
    await page.evaluate(() => { window.ask = null; }); await record(page); await page.evaluate(() => window.late()); await page.waitForTimeout(500);
    assert.equal(await mics(page), 1, "the late one is let go"); assert.equal(await page.getAttribute("#rec", "data-mode"), "live"); await hear(page); await page.click("#rec"); await mode(page, "idle"); assert.equal(await mics(page), 0);
    const after = await words(page); await page.waitForTimeout(300);
    assert.deepEqual((await stored(page)).map(said).sort(), [before, after].filter(s => s !== "No speech recognized.").sort());
    await page.context().close();
  });

  flow("hidden while the microphone is opening: it is let go at once, and nothing records by itself on return", async () => {
    const page = await open(), slow = on => page.evaluate(on => { const real = window.addModule ??= Worklet.prototype.addModule; Worklet.prototype.addModule = on ? async function (...a) { window.opening = true; await new Promise(r => setTimeout(r, 1700)); return real.apply(this, a); } : real; window.opening = false; }, on);
    const away = async (key, back) => {  // for 1250 ms, while it opens
      await slow(true); await page.click(key); await page.waitForFunction(() => window.opening); assert.equal(await mics(page), 1);
      await hide(page, true); assert.equal(await mics(page), 0, "let go while hidden"); await page.waitForTimeout(1250); assert.equal(await mics(page), 0); await hide(page, false);
      await mode(page, back); assert.match(await text(page, ".notice"), back === "paused" ? /in view.*press Resume/ : /in view.*press Record/); await page.waitForTimeout(500);
      assert.equal(await page.getAttribute("#rec", "data-mode"), back); assert.equal(await mics(page), 0); await slow(false);
    };
    await away("#rec", "idle"); assert.equal(await page.locator(".words").count(), 0);
    // hidden while the permission is there already and the device is slow
    await page.evaluate(() => { window.ask = o => new Promise(r => setTimeout(r, 1000)).then(() => window.device(o)); });
    await page.click("#rec"); await page.waitForTimeout(300); await hide(page, true); await page.waitForTimeout(100); await hide(page, false); await mode(page, "idle"); await page.waitForSelector(".notice"); assert.equal(await mics(page), 0);
    // the browser's question hides the page: not the user's doing
    await page.evaluate(() => { const real = navigator.permissions.query; window.known = () => { navigator.permissions.query = real; }; navigator.permissions.query = async () => ({ state: "prompt" }); });
    await page.click("#rec"); await page.waitForTimeout(300); await hide(page, true); await page.waitForTimeout(100); await hide(page, false); await mode(page, "live");
    await page.click("#rec"); await mode(page, "idle");
    let asked = await page.evaluate(() => window.asked);
    // that there was no question becomes known only after the page was hidden: still hidden then, or shown again
    for (const late of [false, true]) {
      await page.evaluate(() => { navigator.permissions.query = () => new Promise(r => { window.answer = () => r({ state: "granted" }); }); window.ask = o => new Promise(r => { window.grant = () => window.device(o).then(r); }); });
      await page.click("#rec"); await page.waitForFunction(n => window.asked > n, asked); await hide(page, true); if (!late) await page.evaluate(() => window.answer()); await hide(page, false);
      if (late) { await page.evaluate(() => window.grant()); await page.waitForTimeout(300); await page.evaluate(() => window.answer()); } else await page.evaluate(() => window.grant());
      await page.waitForFunction(() => document.querySelector("#rec").dataset.mode !== "starting"); assert.equal(await page.getAttribute("#rec", "data-mode"), "idle", late ? "known after the return" : "known while hidden"); assert.match(await text(page, ".notice"), /in view/); assert.equal(await mics(page), 0); asked = await page.evaluate(() => window.asked);
    }
    await page.evaluate(() => { window.known(); window.ask = null; }); await record(page); await hear(page); await pause(page); const before = await words(page);
    await away("#rec", "paused"); assert.equal(await words(page), before);
    await page.click("#rec"); await mode(page, "live"); await hear(page); await page.click("#rec"); await mode(page, "idle"); assert.ok((await words(page)).startsWith(before));
    await page.context().close();
  });

  flow("the last language goes while paused: after Finish, or Stop, the keyboard is on the download; another tab says Paused", async () => {
    const page = await open(), b = await tab(page.context()); await b.click("#open-history"); const row = t => b.waitForSelector(`#history li .text-destructive:text-is("${t}")`);
    await record(page); await hear(page); await row("Recording"); await pause(page); await row("Paused");
    await page.click("#rec"); await mode(page, "live"); await row("Recording"); await pause(page); await row("Paused");
    const gone = () => page.evaluate(async () => { for (const n of await caches.keys()) if (n.startsWith("tinyasr-packs:")) await caches.delete(n); document.dispatchEvent(new Event("visibilitychange")); });
    await gone(); await page.waitForTimeout(300); await page.focus("#side"); await page.keyboard.press("Enter"); await page.waitForSelector("#first-download"); await page.waitForTimeout(200);
    assert.equal(await page.evaluate(() => document.activeElement.id), "first-download");
    await installFirst(page); await record(page); await hear(page); await gone(); await page.waitForTimeout(300); await page.focus("#rec"); await page.keyboard.press("Enter"); await page.waitForSelector("#first-download"); await page.waitForTimeout(200);
    assert.equal(await page.evaluate(() => document.activeElement.id), "first-download");
    await page.context().close();
  });

  flow("by keyboard: focus stays on the keys, holding one does nothing more; and every width has room", async () => {
    const page = await open(), focus = () => page.evaluate(() => document.activeElement.id);
    await page.focus("#rec"); await page.keyboard.press("Enter"); await mode(page, "live"); await hear(page); await page.focus("#side");
    await page.keyboard.down("Enter"); await mode(page, "paused"); for (let i = 0; i < 5; i++) await page.keyboard.down("Enter"); await page.keyboard.up("Enter");
    await page.waitForTimeout(300); assert.equal(await page.getAttribute("#rec", "data-mode"), "paused"); assert.equal(await focus(), "side");
    for (const [width, height, size = 16] of [[1280, 800], [390, 844], [320, 568], [844, 390], [195, 420], [390, 844, 32]]) {  // the last two: 200% on a phone, and text of twice the size
      await page.setViewportSize({ width, height }); await page.evaluate(size => { document.documentElement.style.fontSize = size + "px"; }, size); await page.waitForTimeout(100);
      const label = await page.locator("#side > :last-child").boundingBox(), below = await page.locator("#rec-label").boundingBox();
      assert.ok(label.height < size * 1.5 && label.x + label.width <= width && (!below || label.y + label.height <= below.y), `${width}, text ${size}: label ${JSON.stringify(label)}`);
      const { x, y, width: w, height: tall } = await page.locator("#side").boundingBox(), key = await page.locator("#rec").boundingBox();
      assert.ok(w >= 44 && tall >= 44, `${width}: ${w} by ${tall}`); assert.ok(x >= key.x + key.width && x + w <= width && y + tall <= height, `${width}: at ${x}, ${y}`);
      assert.equal(await page.evaluate(() => document.documentElement.scrollWidth - innerWidth), 0, "no horizontal scroll");
    }
    await page.focus("#rec"); await page.keyboard.press("Enter"); await mode(page, "live"); assert.equal(await focus(), "rec"); await page.focus("#side"); await page.keyboard.press(" "); await mode(page, "paused");
    await page.keyboard.press(" "); await mode(page, "idle"); await page.waitForTimeout(200); assert.equal(await focus(), "rec", "Finish is gone, the big key is next");
    await page.context().close();
  });

  await Promise.all(flows);
});
