import test from "node:test";
import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import { host, installFirst, launch, packUrl, servePack, status, voice } from "./app.mjs";

const text = (page, s) => page.locator(s).innerText();
const label = (page, l) => page.waitForFunction(l => document.querySelector("#rec")?.getAttribute("aria-label") === l && !document.querySelector("#rec").disabled, l);
const fits = async page => assert.equal(await page.evaluate(() => document.documentElement.scrollWidth - innerWidth), 0, "no horizontal scroll");
/** The sample said n times over: long enough to act while it is transcribed. */
function repeated(n) {
  const wav = readFileSync(voice), at = wav.indexOf("data") + 8, long = Buffer.concat([wav.subarray(0, at), ...Array(n).fill(wav.subarray(at))]);
  long.writeUInt32LE(long.length - 8, 4); long.writeUInt32LE(long.length - at, at - 4);
  return long;
}
const mode = (page, m) => page.waitForFunction(m => document.querySelector("#rec")?.dataset.mode === m, m);
/** The stored transcripts, once there are n. Polled here: waitForFunction takes a promise for true. */
async function stored(page, n) {
  for (let i = 0, all; ; i++) {
    all = await page.evaluate(() => new Promise(done => {
      const q = indexedDB.open("earshot", 1);
      q.onsuccess = () => { const all = q.result.transaction("sessions").objectStore("sessions").getAll(); all.onsuccess = () => { q.result.close(); done(all.result); }; };
    }));
    if (all.length === n) return all;
    assert.ok(i < 200, `${all.length} stored in place of ${n}`);
    await page.waitForTimeout(100);
  }
}
const history = async page => { await page.click("#open-history"); await page.waitForSelector("#history"); };
const rows = (page, n) => page.waitForFunction(n => document.querySelectorAll("#history li").length === n, n);
const choose = async (page, id, item) => { await page.click(`${id} [data-more]`); await page.click(`[role=menuitem]:has-text("${item}")`); };
const languages = async page => { await page.click("#open-settings"); await page.click("[role=tab]:has-text('Languages')"); await page.waitForSelector("#packs .pack"); };
const file = name => ({ name, mimeType: "audio/wav", buffer: readFileSync(voice) });
const spoken = /hello.*world.*test.*speech.*today/is;

test("UI flows on the real engine", { timeout: 300000, concurrency: 3 }, async t => {
  const h = await host(t, { root: "dist" }), browser = await launch();
  t.after(() => browser.close());
  const flows = [], flow = (...a) => flows.push(t.test(...a));
  async function open({ install = true, init, ...o } = {}) {
    const context = await browser.newContext({ viewport: { width: 390, height: 844 }, permissions: ["clipboard-read", "clipboard-write", "microphone"], ...o });
    context.setDefaultTimeout(20000);
    if (init) await context.addInitScript(init);
    await servePack(context);
    const page = await context.newPage();
    page.on("pageerror", e => assert.fail("page error: " + e.message));
    page.on("console", m => { if (/Content Security Policy/.test(m.text())) assert.fail(m.text()); });
    await page.goto(h.home);
    if (install) await installFirst(page);
    return page;
  }

  flow("first run: cancel, every error, retry, then ready", async () => {
    const page = await open({ install: false }), c = page.context();
    await status(page, "Needs a language");
    assert.ok(!await page.isVisible("#rec"));
    const attempt = async (handler, expected) => {
      await c.unrouteAll(); await c.route(packUrl, handler);
      await page.click("#first-download");
      await page.waitForFunction(t => document.querySelector("#first-error")?.textContent.includes(t), expected);
    };
    const cors = { "Access-Control-Allow-Origin": "*" };
    await attempt(r => r.fulfill({ status: 503, headers: cors }), "server did not answer");
    await attempt(r => r.fulfill({ body: "cut short", headers: cors }), "arrived damaged");
    await attempt(r => r.abort("internetdisconnected"), "cannot be reached");
    await c.setOffline(true); await attempt(r => r.abort("internetdisconnected"), "No connection"); await c.setOffline(false);
    await c.unrouteAll(); await c.route(packUrl, () => {});  // hangs
    await page.click("#first-download"); await page.click("#first-download:has-text('Cancel')");
    await page.waitForFunction(() => document.querySelector("#first-error")?.textContent === "Download cancelled.");
    await status(page, "Needs a language");
    await c.unrouteAll(); await servePack(c);
    await installFirst(page);
    assert.equal(await page.evaluate(() => document.activeElement.id), "rec");
    await page.context().close();
  });

  flow("a full disk is explained", async () => {
    const page = await open({ install: false, init: () => {
      const put = Cache.prototype.put;
      Cache.prototype.put = function (...a) { return String(a[0].url ?? a[0]).includes("/packs/") ? Promise.reject(new DOMException("full", "QuotaExceededError")) : put.apply(this, a); };
    } });
    await page.click("#first-download");
    await page.waitForFunction(() => document.querySelector("#first-error")?.textContent.includes("Not enough storage"));
    await page.context().close();
  });

  flow("record, words, WAV, playback, keyboard, copy, save, reload, new, delete, undo", async () => {
    const page = await open();
    await page.click("#rec"); await label(page, "Stop recording");
    await page.waitForSelector(".open, .tail");
    await page.waitForTimeout(4500);
    assert.equal(await page.getAttribute("canvas", "data-mode"), "live");
    await fits(page);
    await page.click("#rec"); await page.waitForSelector(".w"); await label(page, "New recording");
    assert.match(await text(page, ".words"), /hello|speech|weather/i);  // the fake microphone may start mid-sentence
    let [d] = await Promise.all([page.waitForEvent("download"), choose(page, "main", "Save recording")]);
    assert.equal(readFileSync(await d.path()).toString("latin1", 0, 4), "RIFF");
    [d] = await Promise.all([page.waitForEvent("download"), choose(page, "main", "Save text")]);
    assert.equal(readFileSync(await d.path(), "utf8").trim(), (await text(page, ".words")).trim());
    await page.click("#copy"); await page.waitForSelector("#copy[aria-label=Copied]");
    assert.match(await page.evaluate(() => navigator.clipboard.readText()), /hello|speech|weather/i);
    await page.click(".w >> nth=3"); await page.waitForSelector(".w[data-now]"); await page.waitForSelector("#play[aria-label=Pause]");
    await page.focus(".w >> nth=0"); await page.keyboard.press("ArrowRight"); await page.keyboard.press("ArrowRight");
    assert.equal(await page.evaluate(() => document.activeElement.dataset.i), "2");
    await page.keyboard.press("Enter");
    const before = await text(page, ".words");
    await page.reload(); await page.waitForSelector(".words");
    assert.equal(await text(page, ".words"), before, "a reload comes back to the transcript");
    assert.equal(await page.locator(".w").count(), 0, "no audio after a reload");
    await page.click("#new"); await page.waitForSelector("#empty"); await label(page, "Record");
    await stored(page, 1);
    await history(page); await page.click("#history li button >> nth=0"); await page.waitForSelector(".words");
    await choose(page, "main", "Delete"); await page.click("#ask >> text=Cancel"); await page.waitForSelector("#ask", { state: "detached" });
    await page.waitForSelector("main [data-more]:focus");
    await choose(page, "main", "Delete"); await page.click("#confirm-delete"); await page.waitForSelector("#empty");
    await page.click("text=Undo"); await page.waitForSelector(".words"); assert.equal(await text(page, ".words"), before);
    await choose(page, "main", "Delete"); await page.click("#confirm-delete"); await page.waitForSelector("#empty");
    await stored(page, 0); await page.reload(); await page.waitForSelector("#empty");
    await page.context().close();
  });

  flow("the list: days, search, rename, delete with undo", async () => {
    const day = 864e5, noon = new Date().setHours(12, 0, 0, 0), words = t => t.split(" ").map((text, i) => ({ text, start: i }));
    const page = await open({ install: false });
    await page.evaluate(all => new Promise(done => {
      const q = indexedDB.open("earshot", 1);
      q.onsuccess = () => { const tx = q.result.transaction("sessions", "readwrite"); for (const s of all) tx.objectStore("sessions").put(s); tx.oncomplete = () => { q.result.close(); done(); }; };
    }), [
      { id: "a", at: noon, lang: "fa", title: "گفت‌وگو", file: null, seconds: 95, words: words("سلام دوستان می‌رویم") },
      { id: "b", at: noon - day, lang: "en", title: "talk.mp3", words: words("an older record without a file field") },
      { id: "c", at: noon - 3 * day, lang: "en", title: null, file: null, seconds: 4000, words: words("three days ago") },
      { id: "d", at: noon - 400 * day, lang: "en", title: null, file: "lecture.wav", seconds: 7, words: words("long ago") }]);
    await page.reload(); await page.waitForSelector("#setup, #empty"); await history(page); await rows(page, 4);
    const weekday = new Date(noon - 3 * day).toLocaleString("en", { weekday: "long" }), month = new Date(noon - 400 * day).toLocaleString("en", { month: "long", year: "numeric" });
    assert.deepEqual(await page.locator("#history h3").allInnerTexts(), ["Today", "Yesterday", weekday, month]);
    assert.deepEqual(await page.locator("#history .name").allInnerTexts(), ["گفت‌وگو", "talk.mp3", "Recording", "lecture.wav"]);
    const list = await text(page, "#history"); for (const s of ["1 min", "1 h 6 min", "7 s", "three days ago"]) assert.ok(list.includes(s), s);
    for (const [q, n] of [["OLDER", 1], ["ميرويم", 1], ["lecture", 1], ["zzz", 0]]) { await page.fill("#find", q); await rows(page, n); }  // Arabic letters, no half-space
    assert.ok(await page.isVisible("text=Nothing matches."));
    await page.fill("#find", ""); await rows(page, 4);

    const row = "#history li[data-session=b]", name = () => page.locator(`${row} .name`).innerText(), field = `${row} [data-rename]`;
    await choose(page, row, "Rename"); await page.fill(field, "  Budget  "); await page.keyboard.press("Enter"); await page.waitForSelector(field, { state: "detached" });
    assert.equal(await name(), "Budget"); await page.waitForFunction(r => document.activeElement.matches(r + " [data-more]"), row);
    await choose(page, row, "Rename"); await page.fill(field, "dropped"); await page.keyboard.press("Escape"); await page.waitForSelector(field, { state: "detached" });
    assert.equal(await name(), "Budget"); assert.ok(await page.isVisible("#history"), "Escape ends the renaming only");
    await page.waitForTimeout(700); await page.reload(); await page.waitForSelector("#setup"); await history(page);
    assert.equal(await name(), "Budget", "kept");
    await choose(page, row, "Rename"); await page.fill(field, ""); await page.click("[role=dialog] h2"); await page.waitForSelector(field, { state: "detached" });
    assert.equal(await name(), "talk.mp3", "an empty name gives the file name back");

    await choose(page, row, "Delete"); assert.match(await text(page, "#ask"), /Delete this transcript\?\s+talk\.mp3/);
    await page.click("#confirm-delete"); await rows(page, 3); await page.click("[role=dialog] >> text=Undo"); await rows(page, 4);
    await page.click("#delete-all"); await page.click("#confirm-delete"); await rows(page, 0); await stored(page, 0);
    await page.click("[role=dialog] >> text=Undo"); await rows(page, 4); await stored(page, 4);
    await page.context().close();
  });

  flow("light and dark: the choice holds, from the first paint", async () => {
    const page = await open({ install: false, colorScheme: "dark", init: () => new MutationObserver((_, o) => { if (document.body) { window.first = document.documentElement.classList.contains("dark"); o.disconnect(); } }).observe(document, { childList: true, subtree: true }) }), dark = () => page.evaluate(() => [document.documentElement.classList.contains("dark"), getComputedStyle(document.body).backgroundColor, document.querySelector("meta[name=theme-color]").content]);
    const night = [true, "rgb(7, 22, 20)", "#071614"], day = [false, "rgb(239, 244, 242)", "#eff4f2"];
    assert.deepEqual(await dark(), night, "follows the system");
    await page.click("#open-settings"); await page.click("[role=radio]:has-text('Light')"); assert.deepEqual(await dark(), day);
    await page.reload(); assert.equal(await page.evaluate(() => window.first), false, "before the body is there"); assert.deepEqual(await dark(), day);
    await page.click("#open-settings"); await page.click("[role=radio]:has-text('System')"); assert.deepEqual(await dark(), night);
    await page.emulateMedia({ colorScheme: "light" }); await page.waitForFunction(() => !document.documentElement.classList.contains("dark")); assert.deepEqual(await dark(), day);
    await page.context().close();
  });

  // From here a page that leaves can no longer write to the database, as it happens when the browser is quick.
  const cutOff = () => {
    const put = IDBObjectStore.prototype.put; let gone = false;
    IDBObjectStore.prototype.put = function (...a) { const r = put.apply(this, a); if (gone) this.transaction.abort(); return r; };
    addEventListener("pagehide", () => { gone = true; localStorage.setItem("seen", document.querySelector(".words")?.innerText ?? ""); }, true);
  };
  const flat = s => s.replace(/\s+/g, " ").trim(), shown = page => page.evaluate(() => localStorage.getItem("seen")).then(flat);

  flow("the words on the page survive leaving, reloading and closing it, and another open tab shows them", async () => {
    const b = await open(), leave = {
      navigate: p => p.goto("about:blank"), reload: p => p.reload(), close: p => p.close({ runBeforeUnload: true }),
      later: async p => { await p.waitForTimeout(3300); await p.goto("about:blank"); },
    };
    await history(b);
    for (const [how, go] of Object.entries(leave)) {
      const a = await b.context().newPage(); await a.addInitScript(cutOff); a.on("dialog", d => d.accept());
      await a.goto(h.home); await label(a, "Record"); await a.click("#rec");
      await a.waitForFunction(() => /\w/.test(document.querySelector(".words")?.innerText)); await go(a);
      await rows(b, 1); const words = await b.waitForFunction(() => localStorage.getItem("seen")).then(() => shown(b));
      await b.waitForFunction(() => !Object.keys(localStorage).some(k => k.startsWith("earshot.left")));
      const [s] = await stored(b, 1); assert.equal(flat(s.words.map(w => w.text).join(" ")), words, how);
      await b.waitForSelector("#history li .text-destructive", { state: "detached" });
      await b.click("#history li button >> nth=0"); await b.waitForSelector(".words"); assert.equal(flat(await text(b, ".words")), words, how + ", in the other tab");
      if (how === "reload") { await a.waitForSelector(".words"); await a.waitForFunction(w => document.querySelector(".words")?.innerText.replace(/\s+/g, " ").trim() === w, words); }
      await choose(b, "main", "Delete"); await b.click("#confirm-delete"); await stored(b, 0); await b.click("[aria-label=Dismiss]"); await b.evaluate(() => localStorage.removeItem("seen")); await history(b);
      if (how !== "close") await a.close();
    }
    await b.context().close();
  });

  flow("a crash costs a second of text at most, also right after the first words", async () => {
    const b = await open(); await history(b);
    for (const wait of [0, 3000]) {
      const a = await b.context().newPage(); await a.goto(h.home); await label(a, "Record"); await a.click("#rec");
      await a.waitForFunction(() => /\w/.test(document.querySelector(".words")?.innerText)); await a.waitForTimeout(wait);
      const before = flat(await text(a, ".words")).split(" "); await a.waitForTimeout(1000);
      a.goto("chrome://crash").catch(() => {}); await a.waitForEvent("crash");
      await rows(b, 1); await b.waitForSelector("#history li .text-destructive", { state: "detached" });
      const [s] = await stored(b, 1); assert.ok(s.words.length >= before.length - 1, `${s.words.length} of ${before.length} words`);  // the guess may still shrink
      await choose(b, "#history li", "Delete"); await b.click("#confirm-delete"); await stored(b, 0); await b.click("[role=dialog] [aria-label=Dismiss]");
    }
    await b.context().close();
  });

  flow("text gives way only to later text, a name only to renaming: whatever a closed page left behind", async () => {
    const page = await open({ install: false }), words = t => t.split(" ").map((text, start) => ({ text, start }));
    await page.evaluate(all => new Promise(done => {
      const q = indexedDB.open("earshot", 1);
      q.onsuccess = () => { const tx = q.result.transaction("sessions", "readwrite"); for (const s of all) tx.objectStore("sessions").put({ at: 9, lang: "en", file: null, seconds: 1, ...s }); tx.oncomplete = () => { q.result.close(); done(); }; };
    }), [{ id: "newer", title: "Given", rev: 5, words: words("stored text wins") }, { id: "older", title: "Given", rev: 5, words: words("stored text") }]);
    await page.evaluate(all => { for (const s of all) localStorage.setItem("earshot.left:" + s.id, JSON.stringify({ at: 9, lang: "en", title: null, file: null, seconds: null, ...s })); localStorage.setItem("earshot.left:broken", "{"); },
      [{ id: "newer", rev: 4, words: words("left") }, { id: "older", rev: 6, words: words("left text wins") }, { id: "never", rev: 6, stored: false, words: words("only left") }, { id: "deleted", rev: 6, stored: true, words: words("must stay away") }]);
    await page.reload(); const all = Object.fromEntries((await stored(page, 3)).map(s => [s.id, [s.name ?? s.title, s.words.map(w => w.text).join(" ")]]));
    assert.deepEqual(all, { newer: ["Given", "stored text wins"], older: ["Given", "left text wins"], never: [null, "only left"] });
    await history(page); await rows(page, 3); await page.waitForFunction(() => !Object.keys(localStorage).some(k => k.startsWith("earshot.left")));
    await page.context().close();
  });

  flow("a microphone that goes quiet is mentioned, until it is heard again", async () => {
    const page = await open({ init: () => { navigator.mediaDevices.getUserMedia = async () => { const c = new AudioContext(), g = c.createGain(), o = c.createOscillator(), d = c.createMediaStreamDestination(); g.gain.value = 0.05; o.connect(g).connect(d); o.start(); window.volume = v => { g.gain.value = v; }; return d.stream; }; } });
    await page.click("#rec"); await label(page, "Stop recording"); await page.waitForTimeout(1000);
    await page.evaluate(() => window.volume(0)); await page.waitForTimeout(6000); assert.equal(await page.locator(".notice").count(), 0, "a pause is no fault");
    await page.waitForSelector(".notice:has-text('No sound')"); assert.equal(await page.getAttribute("#rec", "data-mode"), "live");
    await page.evaluate(() => window.volume(0.05)); await page.waitForSelector(".notice", { state: "detached" });
    await page.context().close();
  });

  flow("a message is in view at the end of a long text", async () => {
    const page = await open({ init: () => { if (!sessionStorage.seeded) localStorage.setItem("earshot.transcripts", JSON.stringify([{ at: Date.now(), lang: "en", title: "long.wav", words: Array.from({ length: 3000 }, (_, i) => ({ text: "word", start: i })) }])); sessionStorage.seeded = 1; } });
    await history(page); await page.click("#history li button >> nth=0"); await page.waitForSelector(".words");
    await page.evaluate(() => scrollTo(0, 1e9)); await page.waitForTimeout(100); assert.ok(await page.evaluate(() => scrollY > 5000));
    await page.setInputFiles("#file", { name: "bad.wav", mimeType: "audio/wav", buffer: Buffer.from("not audio") });
    await page.waitForSelector(".notice"); await label(page, "New recording");
    const { y } = await page.locator(".notice").boundingBox(); assert.ok(y >= 0 && y < 100, "message at " + y);
    assert.match(await text(page, "#title"), /long\.wav/, "the transcript from before is back");
    await page.context().close();
  });

  flow("a lost microphone ends the recording and keeps it", async () => {
    const page = await open();
    await page.click("#rec"); await label(page, "Stop recording"); await page.waitForSelector(".open, .tail"); await page.waitForTimeout(1500);
    await page.evaluate(() => { Object.defineProperty(document, "hidden", { value: true, configurable: true }); document.dispatchEvent(new Event("visibilitychange")); });
    await label(page, "New recording");
    await page.evaluate(() => { delete document.hidden; });
    assert.ok(await page.isVisible("#play"));
    assert.match(await text(page, ".notice"), /no longer in view/);
    await page.context().close();
  });

  flow("a refused microphone is explained", async () => {
    const page = await open({ init: () => { navigator.mediaDevices.getUserMedia = () => Promise.reject(new DOMException("no", "NotAllowedError")); } });
    await page.click("#rec"); await page.waitForSelector("text=Microphone access is blocked");
    await label(page, "Record"); assert.ok(await page.isVisible("#empty"));
    await page.evaluate(() => { navigator.mediaDevices.getUserMedia = () => Promise.reject(new DOMException("in use", "NotReadableError")); });
    await page.click("#rec"); await page.waitForSelector("text=Close other apps that use it");
    await page.context().close();
  });

  flow("files: picker, drop, cancel, unreadable, markup as text", async () => {
    const page = await open();
    await page.setInputFiles("#file", { name: "<img src=x>.wav", mimeType: "audio/wav", buffer: readFileSync(voice) });
    await page.waitForSelector(".w");
    assert.match(await text(page, ".words"), spoken);
    assert.equal(await text(page, "#title"), "<img src=x>.wav"); assert.equal(await page.locator("#title img").count(), 0);
    await page.setInputFiles("#file", { name: "bad.wav", mimeType: "audio/wav", buffer: Buffer.from("not audio") });
    await page.waitForSelector("text=could not be read as audio");
    await stored(page, 1);
    const drop = data => page.evaluate(async data => {
      const dt = new DataTransfer(); dt.items.add(new File([Uint8Array.from(atob(data), c => c.charCodeAt(0))], "dropped.wav", { type: "audio/wav" }));
      dispatchEvent(new DragEvent("dragover", { dataTransfer: dt, cancelable: true })); await new Promise(r => setTimeout(r, 100));
      if (!document.querySelector(".drop")) throw Error("no drop hint");
      dispatchEvent(new DragEvent("drop", { dataTransfer: dt, cancelable: true }));
    }, data);
    await drop(repeated(40).toString("base64"));
    await page.waitForFunction(() => document.querySelector("#rec").getAttribute("aria-label") === "Cancel transcription");
    await page.click("#rec"); await label(page, "New recording");
    await page.context().close();
  });

  flow("languages: search, focus, remove; the transcript survives", async () => {
    const page = await open({ viewport: { width: 1280, height: 800 } });
    await page.setInputFiles("#file", voice); await page.waitForSelector(".w");
    await page.click("#open-settings"); await page.waitForSelector("#storage"); assert.match(await text(page, "#storage"), /used of/);
    await page.click("[role=tab]:has-text('Languages')"); await page.waitForSelector("#packs .pack");
    for (const [q, name] of [["فارسی", "Persian"], ["persian", "Persian"], ["deutsch", "French, German"]]) {
      await page.fill("#search", q); await page.waitForFunction(n => document.querySelector("#packs .pack .sub")?.textContent.startsWith(n) && document.querySelectorAll("#packs .pack").length < 4, name);
    }
    await page.fill("#search", "zzz"); await page.waitForSelector("text=No language matches");
    await page.fill("#search", "ukrainian"); await page.click("#packs [data-act=main]");
    assert.equal(await page.evaluate(() => document.activeElement.textContent), "Keep");
    await page.click("#packs [data-act=remove]"); await status(page, "Needs a language");
    await page.keyboard.press("Escape"); await page.waitForSelector("#packs", { state: "detached" });
    assert.match(await text(page, ".words"), spoken);
    await page.waitForSelector("#first-download");
    await page.context().close();
  });

  flow("choosing a language, 320px, and right-to-left text", async () => {
    const page = await open({ viewport: { width: 320, height: 640 }, init: () => {
      if (!sessionStorage.seeded) localStorage.setItem("earshot.transcripts", JSON.stringify([
      { at: Date.now(), lang: "fa", words: [{ text: "سلام" }, { text: "Android" }, { text: "<b>x</b>" }] }, { at: 0, lang: "ku-Sorani", words: [{ text: "سڵاو" }] }, { words: [null, { text: 5 }] }, null]));
      sessionStorage.seeded = 1;
    } });
    await fits(page);
    await page.click("#lang"); await page.click("[role=menuitemradio]:has-text('Русский')");
    await page.reload(); await page.waitForSelector("#lang"); assert.match(await text(page, "#lang"), /Русский/);
    await page.reload(); await page.waitForSelector("#lang");
    for (const [i, lang] of ["fa", "ckb"].entries()) {  // newest first
      await history(page); await rows(page, 2); await fits(page); await page.locator("#history li button:not([data-more])").nth(i).click(); await page.waitForSelector("[role=dialog]", { state: "detached" });
      assert.deepEqual(await page.locator(".words").evaluateAll(p => p.map(n => [n.lang, n.dir])), [[lang, "rtl"]]);
      assert.equal(await page.locator(".words b").count(), 0);
      await fits(page);
    }
    assert.equal(await page.evaluate(() => localStorage.getItem("earshot.transcripts")), null, "moved to the database");
    await fits(page);
    await languages(page); await fits(page);
    await page.context().close();
  });

  flow("a language without its pack is offered", { skip: !existsSync(".cache/ar.wav") && "needs the Arabic sample" }, async () => {
    const page = await open();
    await page.setInputFiles("#file", ".cache/ar.wav");
    await page.waitForSelector(".notice button:has-text('Download')");
    await page.context().close();
  });

  flow("install button, iOS hint, reduced motion", async () => {
    let page = await open({ reducedMotion: "reduce" });
    await page.evaluate(() => { const e = new Event("beforeinstallprompt", { cancelable: true }); e.prompt = async () => { window.prompted = true; }; dispatchEvent(e); });
    await page.click("#open-settings"); await page.click("#install"); assert.ok(await page.evaluate(() => window.prompted)); await page.keyboard.press("Escape"); await page.waitForSelector("[role=dialog]", { state: "detached" });
    await page.click("#rec"); await label(page, "Stop recording"); await page.waitForTimeout(800); await page.click("#rec"); await label(page, "New recording");
    await page.context().close();
    page = await open({ install: false, userAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)" });
    await page.waitForSelector(".ios"); await page.context().close();
  });
  // ---- review findings ----
  flow("two tabs keep both transcripts, and share deleting and undo", async () => {
    const a = await open(), b = await a.context().newPage();
    await b.goto(h.home); await label(b, "Record");
    await Promise.all([a.setInputFiles("#file", file("a.wav")), b.setInputFiles("#file", file("b.wav"))]);
    await Promise.all([a.waitForSelector(".w"), b.waitForSelector(".w")]);
    await stored(a, 2); await b.reload(); await history(b); await rows(b, 2);
    assert.match(await text(b, "#history"), /a\.wav[^]*b\.wav|b\.wav[^]*a\.wav/);
    await history(a); await rows(a, 2);
    await a.click("#delete-all"); await a.click("#confirm-delete"); await rows(b, 0);
    assert.ok(await b.locator("#empty").count(), "the page of a deleted transcript closes");
    await b.setInputFiles("#file", file("c.wav")); await rows(a, 1); await stored(b, 1);  // a stale tab must not bring the deleted ones back
    await a.click("text=Undo"); await rows(a, 3); await stored(b, 3);
    await a.click("#history li:has-text('a.wav') button >> nth=0"); assert.ok(await a.locator(".w").count(), "undo keeps the audio");
    await a.context().close();
  });

  // ---- several tabs, and writes that fail ----
  const names = (page, ...n) => page.waitForFunction(n => [...document.querySelectorAll("#history .name")].map(e => e.innerText).join() === n.join(), n);
  /** A tab that hears nothing from the others: what it has in memory grows old. */
  const deaf = () => { const real = BroadcastChannel; window.BroadcastChannel = class extends real { set onmessage(f) { if (this.name !== "earshot.sessions") super.onmessage = f; } }; };
  const seed = (page, n) => page.evaluate(n => new Promise(done => {
    const q = indexedDB.open("earshot", 1);
    q.onsuccess = () => { const tx = q.result.transaction("sessions", "readwrite"); for (let i = 0; i < n; i++) tx.objectStore("sessions").put({ id: "s" + i, at: Date.now() - i, lang: "en", title: null, file: `name${i}`, seconds: 9, words: [{ text: "one", start: 0 }, { text: "two", start: 1 }] }); tx.oncomplete = () => { q.result.close(); done(); }; };
  }), n);

  flow("what another tab records cannot be deleted; later, its full text comes back with Undo", async () => {
    const a = await open(), b = await a.context().newPage();
    await a.setInputFiles("#file", file("done.wav")); await a.waitForSelector(".w"); await label(a, "New recording");
    await a.click("#rec"); await a.waitForSelector(".open, .tail"); await stored(a, 2);
    await b.goto(h.home); await label(b, "Record"); await history(b); await rows(b, 2);
    const row = "#history li:has-text('Recording')";
    await b.click(`${row} [data-more]`); await b.waitForSelector("[role=menuitem][data-disabled]:has-text('Delete')"); await b.keyboard.press("Escape");
    assert.equal(await b.locator("#delete-all").count(), 0, "one finished transcript is not a list to clear");
    await b.click("#history li:has-text('done.wav') [data-more]"); await b.click("[role=menuitem]:has-text('Delete')"); await b.click("#confirm-delete"); await rows(b, 1);
    await a.click("#rec"); await label(a, "New recording"); const said = await text(a, ".words");
    await b.waitForSelector("#history li:not(:has-text('Recording'))", { state: "detached" }); await b.waitForFunction(() => /\d+ s/.test(document.querySelector("#history li").innerText));
    await b.waitForSelector(`${row} [data-more]`); await choose(b, row, "Delete"); await b.click("#confirm-delete"); await stored(b, 0); await rows(b, 0);
    assert.ok(await a.waitForSelector("#empty"));
    await b.click("[role=dialog] >> text=Undo"); const [s] = await stored(b, 1); await rows(b, 1);
    assert.equal(s.words.map(w => w.text).join(" ").replace(/\s+/g, " ").trim(), said.replace(/\s+/g, " ").trim()); assert.ok(s.seconds > 1);
    await a.context().close();
  });

  flow("Undo leaves a newer record alone and never doubles a row", async () => {
    const page = await open({ install: false }); await seed(page, 1); await page.reload(); await page.waitForSelector("#setup");
    await history(page); await choose(page, "#history li", "Delete"); await page.click("#confirm-delete"); await stored(page, 0);
    const other = await page.context().newPage(); await other.goto(h.home); await other.waitForSelector("#setup");
    await other.evaluate(() => new Promise(done => {
      const q = indexedDB.open("earshot", 1);
      q.onsuccess = () => { const tx = q.result.transaction("sessions", "readwrite"); tx.objectStore("sessions").put({ id: "s0", at: Date.now(), lang: "en", title: "Newer", file: null, seconds: 20, words: ["one", "two", "three"].map((text, start) => ({ text, start })) }); tx.oncomplete = () => { new BroadcastChannel("earshot.sessions").postMessage(["s0"]); q.result.close(); done(); }; };
    }));
    await names(page, "Newer");
    await page.click("[role=dialog] >> text=Undo"); await page.waitForTimeout(800);
    await names(page, "Newer"); const [s] = await stored(page, 1); assert.equal(s.words.length, 3); assert.equal(s.title, "Newer");
    await page.context().close();
  });

  flow("renaming in another tab changes the name only, while recording and after", async () => {
    const a = await open(), b = await a.context().newPage(); await b.addInitScript(deaf);
    await a.click("#rec"); await a.waitForSelector(".open, .tail"); await stored(a, 1);
    await b.goto(h.home); await label(b, "Record"); await history(b); await rows(b, 1);
    const call = async name => { await choose(b, "#history li", "Rename"); await b.fill("[data-rename]", name); await b.keyboard.press("Enter"); };
    await call("During"); await a.waitForFunction(() => document.querySelector("#title").innerText === "During"); await a.waitForTimeout(2500);
    await a.click("#rec"); await label(a, "New recording"); await a.waitForTimeout(500);
    const [full] = await stored(a, 1); assert.equal(full.title, "During"); assert.ok(full.seconds > 1);
    await call("After"); await a.waitForFunction(() => document.querySelector("#title").innerText === "After");
    assert.deepEqual((await stored(a, 1))[0], { ...full, title: "After", name: "After" });
    assert.ok(await a.isVisible("#play"), "the recording stays");
    await a.context().close();
  });

  // ---- what was deleted stays deleted, and what was said is stored soon ----
  /** The recognizer says only what the test says: window.hear("one two"). */
  const script = () => {
    window.Worker = class extends Worker {
      constructor(url, ...o) { super(url, ...o); if (String(url).includes("recognizer")) window.hear = said => this.hears({ data: { type: "events", ev: [{ type: "partial", open: said.split(" ").map((text, start) => ({ text, start })), tail: [] }] } }); }
      set onmessage(f) { this.hears = f; window.die = () => f({ data: { type: "error", text: "broken" } }); super.onmessage = ev => { if (ev.data.type !== "events") f(ev); }; }
    };
  };
  const blocked = () => Object.defineProperty(window, "localStorage", { get() { throw new DOMException("blocked", "SecurityError"); } });
  const full = () => addEventListener("load", () => { for (let i = 20; i >= 0; i--) try { for (;;) localStorage.setItem("fill" + localStorage.length, "x".repeat(2 ** i)); } catch {} });
  const said = s => s.words.map(w => w.text).join(" ");
  async function tab(context, ...init) {
    const page = await context.newPage(); page.on("dialog", d => d.accept());
    for (const f of init) await page.addInitScript(f);
    await page.goto(h.home); await label(page, "Record"); return page;
  }
  /** Same origin, without the app: looks at localStorage and the database from outside. */
  async function outside(context) { const page = await context.newPage(); await page.goto(h.home + "icons/icon-192.png"); return page; }
  const left = page => page.evaluate(() => Object.keys(localStorage).filter(k => k.startsWith("earshot.left:")).map(k => JSON.parse(localStorage.getItem(k))));
  const erase = (page, id) => page.evaluate(id => new Promise(done => { const q = indexedDB.open("earshot", 1); q.onsuccess = () => { const tx = q.result.transaction("sessions", "readwrite"); if (id) tx.objectStore("sessions").delete(id); else tx.objectStore("sessions").clear(); tx.oncomplete = () => { q.result.close(); done(); }; }; }), id);

  flow("without localStorage each of the first words is stored at once, and later ones soon", async () => {
    const o = await open(), context = o.context(), eye = await outside(context); await o.close();
    for (const lack of [blocked, full]) for (const early of [true, false]) {
      const a = await tab(context, script, lack); await a.click("#rec"); await label(a, "Stop recording");
      for (const s of early ? ["one", "one two", "one two three"] : ["one"]) { await a.evaluate(s => window.hear(s), s); await a.waitForTimeout(60); }
      if (!early) { await a.waitForTimeout(1300); for (const s of ["one two", "one two three"]) { await a.evaluate(s => window.hear(s), s); await a.waitForTimeout(60); } }
      await a.waitForTimeout(250); a.goto("chrome://crash").catch(() => {}); await a.waitForEvent("crash");
      assert.equal(said((await stored(eye, 1))[0]), "one two three", `${lack.name}, ${early ? "early" : "later"}`);
      await erase(eye); await eye.evaluate(() => { for (const k of Object.keys(localStorage)) if (k.startsWith("fill")) localStorage.removeItem(k); });
    }
    await context.close();
  });

  flow("the last guess stays when the recognizer dies, and goes when it was withdrawn", async () => {
    const o = await open(), context = o.context(); await o.close();
    const page = await tab(context, script), begin = async () => { await page.click("#rec"); await label(page, "Stop recording"); await page.evaluate(() => window.hear("one two three")); await stored(page, 1); };
    await begin(); await page.click("#rec"); await page.waitForSelector("text=No speech recognized"); await stored(page, 0);
    await begin(); await page.evaluate(() => window.die()); await label(page, "New recording");
    assert.equal(await text(page, ".words"), "one two three"); assert.ok(await page.isVisible("#play")); await page.waitForTimeout(300); assert.equal(said((await stored(page, 1))[0]), "one two three");
    await context.close();
  });

  flow("a deleted transcript does not come back from what a closed page left, whoever deleted it", async () => {
    const o = await open(), context = o.context(), eye = await outside(context); await o.close();
    for (const how of ["a tab without localStorage", "an older version"]) {
      const a = await tab(context, script); await a.click("#rec"); await label(a, "Stop recording"); await a.evaluate(() => window.hear("one two")); await stored(eye, 1); await a.waitForTimeout(200);
      await a.goto("about:blank"); await a.close(); assert.equal((await left(eye)).length, 1, "left behind");
      if (how === "an older version") await erase(eye);  // it knows nothing of the snapshot
      else { const b = await tab(context, blocked); await history(b); await rows(b, 1); await choose(b, "#history li", "Delete"); await b.click("#confirm-delete"); await stored(eye, 0); await b.click("[role=dialog] [aria-label=Dismiss]"); await b.close(); }
      assert.equal((await left(eye)).length, 1, "still there");
      const z = await tab(context); for (let i = 0; i < 50 && (await left(eye)).length; i++) await z.waitForTimeout(100);
      assert.deepEqual(await left(eye), [], how); await z.waitForTimeout(300); await stored(eye, 0); await history(z); await rows(z, 0); await z.close();
    }
    await context.close();
  });

  flow("a retry does not bring back what another tab stored and deleted meanwhile", async () => {
    const o = await open(), context = o.context(), eye = await outside(context); await o.close();
    const failing = () => { const put = IDBObjectStore.prototype.put; window.fail = true; IDBObjectStore.prototype.put = function (...a) { const r = put.apply(this, a); if (window.fail) this.transaction.abort(); return r; }; };
    for (const known of [true, false]) for (const hears of [true, false]) {
      await eye.evaluate(stored => localStorage.setItem("earshot.left:x", JSON.stringify({ id: "x", at: Date.now(), lang: "en", title: null, file: null, seconds: null, rev: 7, stored, words: [{ text: "one", start: 0 }, { text: "two", start: 1 }] })), known);
      if (known) await eye.evaluate(() => new Promise(done => { const q = indexedDB.open("earshot", 1); q.onsuccess = () => { const tx = q.result.transaction("sessions", "readwrite"); tx.objectStore("sessions").put({ id: "x", at: Date.now(), lang: "en", title: null, name: null, file: null, seconds: null, rev: 3, words: [{ text: "one", start: 0 }] }); tx.oncomplete = () => { q.result.close(); done(); }; }; }));
      const z = await tab(context, failing, ...(hears ? [] : [deaf])); await z.waitForSelector("#unsaved");
      const b = await tab(context); for (let i = 0; i < 50 && (await left(eye)).length; i++) await b.waitForTimeout(100);
      assert.equal(said((await stored(eye, 1))[0]), "one two");
      if (hears) await z.waitForSelector("#unsaved", { state: "detached" });  // there is nothing left to try
      await history(b); await rows(b, 1); await choose(b, "#history li", "Delete"); await b.click("#confirm-delete"); await stored(eye, 0); await b.click("[role=dialog] [aria-label=Dismiss]"); await b.close();
      await z.evaluate(() => { window.fail = false; }); if (!hears) await z.click("#unsaved >> text=Try again");
      await z.evaluate(() => document.dispatchEvent(new Event("visibilitychange"))); await z.waitForSelector("#unsaved", { state: "detached" }); await z.waitForTimeout(500);
      await stored(eye, 0); await history(z); await rows(z, 0); await z.close();
    }
    await context.close();
  });

  flow("a retry of the last save loses nothing, and respects a deletion", async () => {
    const page = await open({ init: () => { const put = IDBObjectStore.prototype.put; window.fail = true; IDBObjectStore.prototype.put = function (s) { const r = put.call(this, s); if (window.fail && s.seconds) this.transaction.abort(); return r; }; } });
    for (const deleted of [false, true]) {
      await page.evaluate(() => { window.fail = true; }); await page.setInputFiles("#file", voice); await page.waitForSelector(".w"); await label(page, "New recording"); await page.waitForSelector("#unsaved");
      const [early] = await stored(page, 1); assert.equal(early.seconds, null, "stored on the way");
      if (deleted) await erase(page, early.id);
      await page.evaluate(() => { window.fail = false; }); await page.click("#unsaved >> text=Try again"); await page.waitForSelector("#unsaved", { state: "detached" });
      if (deleted) { await page.waitForSelector("#empty"); await page.waitForTimeout(300); await stored(page, 0); }
      else { const [s] = await stored(page, 1); assert.ok(s.seconds > 1); await erase(page); await page.click("#new"); }
    }
    await page.context().close();
  });

  flow("a page that leaves keeps a name it never heard of", async () => {
    const b = await open(), a = await b.context().newPage(); await a.addInitScript(deaf); a.on("dialog", d => d.accept());
    await a.goto(h.home); await label(a, "Record"); await a.click("#rec"); await a.waitForSelector(".open, .tail"); await stored(a, 1);
    await history(b); await rows(b, 1); await choose(b, "#history li", "Rename"); await b.fill("[data-rename]", "Given"); await b.keyboard.press("Enter"); await b.waitForTimeout(300);
    const n = (await stored(b, 1))[0].words.length; await a.waitForTimeout(2500); assert.notEqual(await text(a, "#title"), "Given");
    await a.goto("about:blank"); await b.waitForTimeout(1500);
    const [s] = await stored(b, 1); assert.equal(s.title, "Given"); assert.ok(s.words.length > n); await names(b, "Given");
    await b.context().close();
  });

  flow("a recording is freed when the tab that deleted it can no longer undo", async () => {
    const init = () => { const real = URL.createObjectURL; URL.createObjectURL = o => window.sound = real.call(URL, o); };
    const a = await open({ init }), heard = () => a.evaluate(() => fetch(window.sound).then(r => r.ok, () => false));
    for (const end of ["dismiss", "close"]) {
      const b = await a.context().newPage(); await b.goto(h.home); await label(b, "Record");
      await a.setInputFiles("#file", file("a.wav")); await a.waitForSelector(".w"); await label(a, "New recording");
      await history(b); await rows(b, 1); await choose(b, "#history li", "Delete"); await b.click("#confirm-delete"); await a.waitForSelector("#empty");
      await a.waitForTimeout(300); assert.ok(await heard(), "kept while it can be undone");
      if (end === "dismiss") await b.click("[role=dialog] [aria-label=Dismiss]"); else await b.close();
      for (let i = 0; i < 20 && await heard(); i++) await a.waitForTimeout(100);
      assert.ok(!await heard(), end);
      if (end === "dismiss") await b.close();
    }
    await a.context().close();
  });

  flow("a write that fails says so and shows what is still there", async () => {
    const page = await open({ init: () => {  // window.fail: which kind of write breaks
      for (const kind of ["delete", "put"]) { const real = IDBObjectStore.prototype[kind]; IDBObjectStore.prototype[kind] = function (...a) { const r = real.apply(this, a); if (window.fail === kind) this.transaction.abort(); return r; }; }
      const drop = Cache.prototype.delete; Cache.prototype.delete = function (...a) { return window.fail === "pack" ? Promise.reject(new Error("locked")) : drop.apply(this, a); };
      const all = IDBObjectStore.prototype.getAll; IDBObjectStore.prototype.getAll = function () { if (sessionStorage.unreadable) throw new Error("unreadable"); return all.call(this); };
    } });
    await seed(page, 25); await page.reload(); await page.waitForSelector("#rec"); await history(page); await rows(page, 25);
    const fail = kind => page.evaluate(k => { window.fail = k; }, kind), says = async t => { await page.waitForSelector(`[role=dialog] .notice:has-text("${t}")`); await page.click("[role=dialog] .notice [aria-label='Dismiss message']"); };
    await fail("delete"); await page.click("#delete-all"); await page.click("#confirm-delete"); await says("could not be deleted");
    await rows(page, 25); await stored(page, 25); assert.equal(await page.locator(".toast").count(), 0, "no success");
    // the second of 25 throws at once: the first must not be gone
    await page.evaluate(() => { const real = IDBObjectStore.prototype.delete; let n = 0; window.fail = ""; IDBObjectStore.prototype.delete = function (...a) { if (++n === 2) { IDBObjectStore.prototype.delete = real; throw new Error("broken"); } return real.apply(this, a); }; });
    await page.click("#delete-all"); await page.click("#confirm-delete"); await says("could not be deleted"); await rows(page, 25); await stored(page, 25);
    await fail("put"); await choose(page, "#history li[data-session=s1]", "Rename"); await page.fill("[data-rename]", "New"); await page.keyboard.press("Enter"); await says("could not be stored");
    assert.equal(await text(page, "#history li[data-session=s1] .name"), "name1");
    await fail(""); await choose(page, "#history li[data-session=s1]", "Delete"); await page.click("#confirm-delete"); await stored(page, 24);
    await fail("put"); await page.click("[role=dialog] >> text=Undo"); await rows(page, 25); await page.waitForFunction(() => /One transcript could not be stored/.test(document.querySelector("#unsaved")?.textContent));
    await fail(""); await page.keyboard.press("Escape"); await page.click("#unsaved >> text=Try again"); await stored(page, 25); await page.waitForSelector("#unsaved", { state: "detached" });
    await fail("pack"); await languages(page); await page.click("#packs [data-act=main]"); await page.click("#packs [data-act=remove]"); await page.waitForSelector("#packs [role=alert]:has-text('locked')");
    await page.evaluate(() => { sessionStorage.unreadable = 1; }); await page.reload(); await page.waitForSelector(".notice:has-text('could not be read')");
    await page.context().close();
  });

  flow("without the engine: said, transcripts readable, and a way to try again", async () => {
    const context = await browser.newContext({ viewport: { width: 390, height: 844 } }), page = await context.newPage(); context.setDefaultTimeout(20000);
    page.on("pageerror", e => assert.fail("page error: " + e.message));
    await context.addInitScript(() => { if (!sessionStorage.seeded) localStorage.setItem("earshot.transcripts", JSON.stringify([{ at: 1, lang: "fa", title: "old.wav", words: [{ text: "سلام" }] }])); sessionStorage.seeded = 1; });
    await context.route("**/engine.js", r => r.abort());
    await page.goto(h.home); await status(page, "Could not start"); await page.waitForSelector(".notice:has-text('could not start')");
    await page.click("#open-settings"); assert.ok(await page.isDisabled("[role=tab]:has-text('Languages')")); await page.click("[role=radio]:has-text('Dark')"); await page.keyboard.press("Escape"); await page.waitForSelector("[role=dialog]", { state: "detached" });
    await history(page); assert.match(await text(page, "#history"), /old\.wav\s[^]*Persian/); await page.click("#history li button >> nth=0"); await page.waitForSelector("text=سلام");
    await context.unroute("**/engine.js"); await page.click(".notice button:has-text('Try again')"); await status(page, "Needs a language");
    await context.close();
  });

  flow("light and dark work without the script of the first paint", async () => {
    const context = await browser.newContext({ colorScheme: "light" }), page = await context.newPage(); context.setDefaultTimeout(20000);
    page.on("pageerror", e => assert.fail("page error: " + e.message));
    await context.route("**/theme.js", r => r.abort()); await page.goto(h.home); await status(page, "Needs a connection to open");
    await page.click("#open-settings"); await page.click("[role=radio]:has-text('Dark')");
    assert.equal(await page.evaluate(() => getComputedStyle(document.body).backgroundColor), "rgb(7, 22, 20)");
    await context.close();
  });

  flow("a transcript that does not fit stays announced until it is stored", async () => {
    const page = await open(), cdp = await page.context().newCDPSession(page), origin = new URL(h.home).origin;
    await cdp.send("Storage.overrideQuotaForOrigin", { origin, quotaSize: 1 });
    for (const n of [1, 2]) {  // the second failure must be as visible as the first
      await page.setInputFiles("#file", voice); await page.waitForSelector(".w"); await label(page, "New recording");
      await page.waitForFunction(n => document.querySelector("#unsaved")?.textContent.startsWith(n === 1 ? "One transcript" : "2 transcripts"), n);
    }
    const [d] = await Promise.all([page.waitForEvent("download"), page.click("#unsaved >> text=Save text")]);
    assert.match(readFileSync(await d.path(), "utf8"), /voice\.wav[^]*hello[^]*voice\.wav[^]*hello/i);
    await page.click("#unsaved >> text=Try again"); await page.waitForTimeout(300); assert.ok(await page.isVisible("#unsaved"));
    await cdp.send("Storage.overrideQuotaForOrigin", { origin });
    await page.click("#unsaved >> text=Try again"); await page.waitForSelector("#unsaved", { state: "detached" });
    await stored(page, 2);
    await page.context().close();
  });

  flow("a dead database connection is opened again", async () => {
    const page = await open({ init: () => { const real = IDBDatabase.prototype.transaction; window.broken = 0; IDBDatabase.prototype.transaction = function (...a) { if (window.kill === undefined && window.armed) window.kill = this; if (this === window.kill) { window.broken++; throw new DOMException("The connection was lost", "InvalidStateError"); } return real.apply(this, a); }; } });
    await page.evaluate(() => { window.armed = true; });
    await page.setInputFiles("#file", voice); await page.waitForSelector(".w"); await label(page, "New recording");
    await page.waitForFunction(() => window.broken > 0); await page.reload(); await stored(page, 1);
    await page.context().close();
  });

  flow("a press held on Cancel past the end never opens the microphone", async () => {
    const page = await open({ init: () => { const m = navigator.mediaDevices, real = m.getUserMedia.bind(m); window.mics = 0; m.getUserMedia = o => { window.mics++; return real(o); }; } });
    const long = { name: "long.wav", mimeType: "audio/wav", buffer: repeated(12) };
    const start = async () => { await page.setInputFiles("#file", long); await mode(page, "file"); };
    await start(); await page.hover("#rec", { force: true }); await page.mouse.down();
    await mode(page, "idle"); await page.waitForTimeout(1000); await page.mouse.up();
    await page.waitForTimeout(300); assert.equal(await page.evaluate(() => window.mics), 0, "pointer");
    await start(); await page.focus("#rec"); await page.keyboard.down(" ");
    await mode(page, "idle"); await page.waitForTimeout(1000); await page.keyboard.up(" ");
    await page.waitForTimeout(300); assert.equal(await page.evaluate(() => window.mics), 0, "space");
    await start(); await page.focus("#rec"); await page.keyboard.down("Enter");  // cancels at once, then repeats
    await mode(page, "idle"); for (let i = 0; i < 5; i++) await page.keyboard.down("Enter"); await page.keyboard.up("Enter");
    await page.waitForTimeout(300); assert.equal(await page.evaluate(() => window.mics), 0, "enter");
    // a new press right after a file ends is meant
    await page.evaluate(() => { const k = document.querySelector("#rec"); let was = ""; new MutationObserver((_, o) => {
      if (was === "file" && k.dataset.mode === "idle") { o.disconnect(); for (const t of ["pointerdown", "pointerup"]) k.dispatchEvent(new PointerEvent(t, { bubbles: true, isPrimary: true })); k.click(); }
      was = k.dataset.mode;
    }).observe(k, { attributes: true }); });
    await page.setInputFiles("#file", voice); await mode(page, "live");
    await page.context().close();
  });

  flow("setup waits for the first-visit reload; a cancelled download stays cancelled", async () => {
    const context = await browser.newContext({ viewport: { width: 390, height: 844 } }); context.setDefaultTimeout(20000);
    let release, loads = 0; const held = new Promise(r => { release = r; });
    await context.route("**/sw.js", async r => { await held; await r.continue(); });
    const page = await context.newPage(); page.on("framenavigated", () => loads++);
    await page.goto(h.home); await page.waitForSelector("#first-download");
    assert.ok(await page.isDisabled("#first-download"));
    for (const s of ["main", "nav", "section[aria-label='First download']"]) assert.ok(await page.evaluate(s => document.querySelector(s).inert, s), s);
    release();
    await page.waitForFunction(() => crossOriginIsolated && document.querySelector("#first-download")?.disabled === false);
    assert.equal(loads, 2);
    await context.route(packUrl, () => {});  // hangs
    await page.click("#first-download"); await page.click("#first-download:has-text('Cancel')"); await page.waitForSelector("#first-error");
    await context.unrouteAll(); await servePack(context);
    await page.reload(); await page.waitForFunction(() => document.querySelector("#first-download")?.disabled === false); await page.waitForTimeout(1500);
    assert.match(await text(page, "#first-download"), /Download/); await status(page, "Needs a language");
    await context.close();
  });

  flow("installs and removals show in other tabs", async () => {
    const a = await open(), b = await a.context().newPage();
    await b.goto(h.home); await label(b, "Record");
    await languages(a); await a.click("#packs [data-act=main]"); await a.click("#packs [data-act=remove]");
    await status(b, "Needs a language"); await b.waitForSelector("#first-download");
    await b.click("#first-download"); await b.waitForSelector("#rec"); await status(a, "Ready for offline use");
    // a tab that missed the message catches up when it is shown
    await b.evaluate(async () => { for (const n of await caches.keys()) if (n.startsWith("tinyasr-packs:")) await caches.delete(n); document.dispatchEvent(new Event("visibilitychange")); });
    await status(b, "Needs a language");
    await a.context().close();
  });

  flow("the policy allows no inline style, and nothing needs one", async () => {
    assert.doesNotMatch(readFileSync("dist/index.html", "utf8"), /nonce|unsafe-inline/);
    const page = await open();  // open() fails on any policy violation
    await languages(page);
    assert.equal(await page.evaluate(() => getComputedStyle(document.documentElement).overflow), "hidden", "the page behind does not scroll");
    await page.keyboard.press("Escape"); await page.waitForSelector("#packs", { state: "detached" });
    assert.equal(await page.evaluate(() => getComputedStyle(document.documentElement).overflow), "visible");
    await page.click("#lang"); await page.waitForSelector("[role=menuitemradio]"); await page.keyboard.press("Escape");
    assert.equal(await page.locator("style").count(), 0);
    await page.context().close();
  });

  flow("closing a sheet returns focus to its opener", async () => {
    const page = await open();
    for (const id of ["open-history", "open-settings"]) for (const how of ["Escape", "Close", "swipe", "outside"]) {
      await page.focus("#" + id); await page.keyboard.press("Enter"); await page.waitForSelector("[role=dialog] h2"); await page.waitForTimeout(700);
      if (how === "Escape") await page.keyboard.press("Escape");
      if (how === "Close") await page.click("[role=dialog] button[aria-label^=Close]");
      if (how === "outside") await page.mouse.click(195, 12);
      if (how === "swipe") { const b = await page.locator("[role=dialog] h2").boundingBox(); await page.mouse.move(b.x + 5, b.y + 5); await page.mouse.down(); await page.mouse.move(b.x + 5, b.y + 260, { steps: 12 }); await page.mouse.up(); }
      await page.waitForSelector("[role=dialog]", { state: "detached" });
      assert.equal(await page.evaluate(() => document.activeElement.id), id, how);
    }
    await page.context().close();
  });

  flow("reduced motion: still rings, and no frames while nothing changes", async () => {
    const page = await open({ reducedMotion: "reduce", init: () => { const raf = requestAnimationFrame; window.frames = 0; window.requestAnimationFrame = f => { window.frames++; return raf(f); }; } });
    await page.click("#rec"); await label(page, "Stop recording"); await page.waitForTimeout(1500);
    const scales = await page.evaluate(async () => { const out = new Set(); for (let i = 0; i < 20; i++) { for (const n of [...document.querySelectorAll("#rec > span")].slice(0, 2)) out.add(n.style.transform); await new Promise(r => setTimeout(r, 50)); } return [...out]; });
    assert.ok(scales.every(s => !s || s === "none"), scales.join());
    await page.click("#rec"); await label(page, "New recording");
    const frames = () => page.evaluate(async () => { const n = window.frames; await new Promise(r => setTimeout(r, 1000)); return window.frames - n; });
    await page.setInputFiles("#file", { name: "l.wav", mimeType: "audio/wav", buffer: repeated(60) }); await mode(page, "file"); await page.waitForTimeout(600);
    const during = await frames(); assert.ok(during < 40, during + " frames in a second of file progress");  // only as it advances
    await page.click("#rec"); await page.waitForFunction(() => document.querySelector("#rec").dataset.mode === "idle"); await page.waitForTimeout(2500);
    assert.ok(await frames() < 10, "idle");  // a loop makes 60; a toast leaving makes one or two
    // a download that is waiting: shown as progress, but nothing changes
    await languages(page); await page.click("#packs [data-act=main]"); await page.click("#packs [data-act=remove]"); await page.keyboard.press("Escape");
    await page.context().unrouteAll(); await page.context().route(packUrl, () => {});
    await page.click("#first-download"); await page.waitForSelector("text=Connecting"); await page.waitForTimeout(1500);
    assert.ok(await frames() < 10, "waiting download");
    await page.context().close();
  });

  flow("a finished recording without text can be deleted", async () => {
    const page = await open({ init: () => { navigator.mediaDevices.getUserMedia = async () => { const c = new AudioContext(), g = c.createGain(), o = c.createOscillator(), d = c.createMediaStreamDestination(); g.gain.value = 0.02; o.connect(g).connect(d); o.start(); return d.stream; }; } });
    await page.click("#rec"); await label(page, "Stop recording"); await page.waitForTimeout(1500);
    await page.click("#rec"); await label(page, "New recording");
    await page.waitForSelector("text=No speech recognized"); assert.ok(await page.isDisabled("#copy"));
    await choose(page, "main", "Delete"); await page.click("#confirm-delete"); await page.waitForSelector("#empty");
    await page.context().close();
  });

  await Promise.all(flows);
});
