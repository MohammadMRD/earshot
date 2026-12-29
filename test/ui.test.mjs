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
const sessions = (page, n) => page.waitForFunction(n => document.querySelectorAll(".session").length === n, n);
const spoken = /hello.*world.*test.*speech.*today/is;

test("UI flows on the real engine", { timeout: 170000, concurrency: 3 }, async t => {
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
    await status(page, "Needs a language pack");
    assert.ok(!await page.isVisible("#rec"));
    const attempt = async (handler, expected) => {
      await c.unrouteAll(); await c.route(packUrl, handler);
      await page.click("#first-download");
      await page.waitForFunction(t => document.querySelector("#first-error")?.textContent.includes(t), expected);
    };
    const cors = { "Access-Control-Allow-Origin": "*" };
    await attempt(r => r.fulfill({ status: 503, headers: cors }), "server did not answer");
    await attempt(r => r.fulfill({ body: "cut short", headers: cors }), "arrived damaged");
    await attempt(r => r.abort("internetdisconnected"), "No connection");
    await c.unrouteAll(); await c.route(packUrl, () => {});  // hangs
    await page.click("#first-download"); await page.click("#first-download:has-text('Cancel')");
    await page.waitForFunction(() => document.querySelector("#first-error")?.textContent === "Download cancelled.");
    await status(page, "Needs a language pack");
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

  flow("record, words, WAV, playback, keyboard, copy, save, reload, clear, undo", async () => {
    const page = await open();
    await page.click("#rec"); await label(page, "Stop recording");
    await page.waitForSelector(".open, .tail");
    await page.waitForTimeout(4500);
    assert.equal(await page.getAttribute("canvas", "data-mode"), "live");
    await fits(page);
    await page.click("#rec"); await page.waitForSelector(".w");
    assert.match(await text(page, ".words"), /hello|speech|weather/i);  // the fake microphone may start mid-sentence
    let [d] = await Promise.all([page.waitForEvent("download"), page.click("text=Save WAV")]);
    assert.equal(readFileSync(await d.path()).toString("latin1", 0, 4), "RIFF");
    [d] = await Promise.all([page.waitForEvent("download"), page.click("#save-txt")]);
    assert.equal(readFileSync(await d.path(), "utf8").trim(), (await text(page, ".words")).trim());
    await page.click("#copy"); await page.waitForSelector("text=Copied");
    assert.match(await page.evaluate(() => navigator.clipboard.readText()), /hello|speech|weather/i);
    await page.click(".w >> nth=3"); await page.waitForSelector(".w[data-now]"); await page.waitForSelector("text=Pause");
    await page.focus(".w >> nth=0"); await page.keyboard.press("ArrowRight"); await page.keyboard.press("ArrowRight");
    assert.equal(await page.evaluate(() => document.activeElement.dataset.i), "2");
    await page.keyboard.press("Enter");
    const before = await text(page, ".words");
    await page.reload(); await page.waitForSelector(".words");
    assert.equal(await text(page, ".words"), before);
    assert.equal(await page.locator(".w").count(), 0, "no audio after a reload");
    await page.click("#clear"); await page.waitForSelector("#empty");
    await page.click("text=Undo"); await page.waitForSelector(".words");
    await page.click("#clear"); await page.waitForSelector("#empty"); await page.reload(); await page.waitForSelector("#empty");
    await page.context().close();
  });

  flow("a lost microphone ends the recording and keeps it", async () => {
    const page = await open();
    await page.click("#rec"); await label(page, "Stop recording"); await page.waitForSelector(".open, .tail"); await page.waitForTimeout(1500);
    await page.evaluate(() => { Object.defineProperty(document, "hidden", { value: true, configurable: true }); document.dispatchEvent(new Event("visibilitychange")); });
    await label(page, "Record");
    await page.evaluate(() => { delete document.hidden; });
    assert.ok(await page.isVisible("text=Save WAV"));
    assert.match(await text(page, ".notice"), /interrupted|stopped/i);
    await page.context().close();
  });

  flow("a refused microphone is explained", async () => {
    const page = await open({ init: () => { navigator.mediaDevices.getUserMedia = () => Promise.reject(new DOMException("no", "NotAllowedError")); } });
    await page.click("#rec"); await page.waitForSelector("text=Microphone access is blocked");
    await label(page, "Record"); assert.ok(await page.isVisible("#empty"));
    await page.context().close();
  });

  flow("files: picker, drop, cancel, unreadable, markup as text", async () => {
    const page = await open();
    await page.setInputFiles("#file", { name: "<img src=x>.wav", mimeType: "audio/wav", buffer: readFileSync(voice) });
    await page.waitForSelector(".w");
    assert.match(await text(page, ".words"), spoken);
    assert.match(await text(page, ".meta"), /<img src=x>\.wav/); assert.equal(await page.locator(".meta img").count(), 0);
    await page.setInputFiles("#file", { name: "bad.wav", mimeType: "audio/wav", buffer: Buffer.from("not audio") });
    await page.waitForSelector("text=could not be read as audio");
    await page.waitForFunction(() => document.querySelectorAll(".session").length === 1);
    const drop = data => page.evaluate(async data => {
      const dt = new DataTransfer(); dt.items.add(new File([Uint8Array.from(atob(data), c => c.charCodeAt(0))], "dropped.wav", { type: "audio/wav" }));
      dispatchEvent(new DragEvent("dragover", { dataTransfer: dt, cancelable: true })); await new Promise(r => setTimeout(r, 100));
      if (!document.querySelector(".drop")) throw Error("no drop hint");
      dispatchEvent(new DragEvent("drop", { dataTransfer: dt, cancelable: true }));
    }, data);
    await drop(repeated(40).toString("base64"));
    await page.waitForFunction(() => document.querySelector("#rec").getAttribute("aria-label") === "Cancel transcription");
    await page.click("#rec"); await label(page, "Record");
    await page.waitForSelector("text=/cancelled|so far/");
    await page.context().close();
  });

  flow("languages: search, focus, remove; the transcript survives", async () => {
    const page = await open({ viewport: { width: 1280, height: 800 } });
    await page.setInputFiles("#file", voice); await page.waitForSelector(".w");
    await page.click("#open-packs"); await page.waitForSelector("#packs .pack");
    assert.match(await text(page, "#storage"), /used of/);
    for (const [q, name] of [["فارسی", "Persian"], ["persian", "Persian"], ["deutsch", "French, German"]]) {
      await page.fill("#search", q); await page.waitForFunction(n => document.querySelector("#packs .pack .sub")?.textContent.startsWith(n) && document.querySelectorAll("#packs .pack").length < 4, name);
    }
    await page.fill("#search", "zzz"); await page.waitForSelector("text=No language matches");
    await page.fill("#search", "ukrainian"); await page.click("#packs [data-act=main]");
    assert.equal(await page.evaluate(() => document.activeElement.textContent), "Keep");
    await page.click("#packs [data-act=remove]"); await status(page, "Needs a language pack");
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
    await page.reload(); await page.waitForSelector(".words");
    assert.equal(await page.locator(".words").count(), 2);
    assert.deepEqual(await page.locator(".words").evaluateAll(p => p.map(n => [n.lang, n.dir])), [["ckb", "rtl"], ["fa", "rtl"]], "oldest first");
    assert.equal(await page.locator(".words b").count(), 0);
    assert.equal(await page.evaluate(() => localStorage.getItem("earshot.transcripts")), null, "moved to the database");
    await fits(page);
    await page.click("#open-packs"); await page.waitForSelector("#packs .pack"); await fits(page);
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
    await page.click("#install"); assert.ok(await page.evaluate(() => window.prompted));
    await page.click("#rec"); await label(page, "Stop recording"); await page.waitForTimeout(800); await page.click("#rec"); await label(page, "Record");
    await page.context().close();
    page = await open({ install: false, userAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)" });
    await page.waitForSelector(".ios"); await page.context().close();
  });
  // ---- review findings ----
  flow("two tabs keep both transcripts, and share clearing and undo", async () => {
    const a = await open(), b = await a.context().newPage();
    await b.goto(h.home); await label(b, "Record");
    const file = name => ({ name, mimeType: "audio/wav", buffer: readFileSync(voice) });
    await Promise.all([a.setInputFiles("#file", file("a.wav")), b.setInputFiles("#file", file("b.wav"))]);
    await Promise.all([sessions(a, 2), sessions(b, 2), a.waitForSelector(".w"), b.waitForSelector(".w")]);
    await label(a, "Record"); await label(b, "Record");
    await b.reload(); await sessions(b, 2);
    assert.match(await text(b, "main"), /a\.wav[^]*b\.wav|b\.wav[^]*a\.wav/);
    await a.click("#clear"); await sessions(b, 0);
    await b.setInputFiles("#file", file("c.wav")); await sessions(a, 1);  // a stale tab must not bring the cleared ones back
    await b.reload(); await sessions(b, 1);
    await a.click("text=Undo"); await sessions(a, 3); await sessions(b, 3);
    assert.equal(await a.locator(".session:has-text('a.wav') .w").first().count(), 1, "undo keeps the audio");
    await b.reload(); await sessions(b, 3);
    await a.context().close();
  });

  flow("a transcript that does not fit stays announced until it is stored", async () => {
    const page = await open(), cdp = await page.context().newCDPSession(page), origin = new URL(h.home).origin;
    await cdp.send("Storage.overrideQuotaForOrigin", { origin, quotaSize: 1 });
    for (const n of [1, 2]) {  // the second failure must be as visible as the first
      await page.setInputFiles("#file", voice); await sessions(page, n); await label(page, "Record");
      await page.waitForFunction(n => document.querySelector("#unsaved")?.textContent.startsWith(n === 1 ? "One transcript" : "2 transcripts"), n);
    }
    const [d] = await Promise.all([page.waitForEvent("download"), page.click("#unsaved >> text=Save text")]);
    assert.match(readFileSync(await d.path(), "utf8"), /hello[^]*hello/i);
    await page.click("#unsaved >> text=Try again"); await page.waitForTimeout(300); assert.ok(await page.isVisible("#unsaved"));
    await cdp.send("Storage.overrideQuotaForOrigin", { origin });
    await page.click("#unsaved >> text=Try again"); await page.waitForSelector("#unsaved", { state: "detached" });
    await page.reload(); await sessions(page, 2);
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
    assert.match(await text(page, "#first-download"), /Download/); await status(page, "Needs a language pack");
    await context.close();
  });

  flow("installs and removals show in other tabs", async () => {
    const a = await open(), b = await a.context().newPage();
    await b.goto(h.home); await label(b, "Record");
    await a.click("#open-packs"); await a.click("#packs [data-act=main]"); await a.click("#packs [data-act=remove]");
    await status(b, "Needs a language pack"); await b.waitForSelector("#first-download");
    await b.click("#first-download"); await b.waitForSelector("#rec"); await status(a, "Ready for offline use");
    // a tab that missed the message catches up when it is shown
    await b.evaluate(async () => { for (const n of await caches.keys()) if (n.startsWith("tinyasr-packs:")) await caches.delete(n); document.dispatchEvent(new Event("visibilitychange")); });
    await status(b, "Needs a language pack");
    await a.context().close();
  });

  flow("the policy allows no inline style, and nothing needs one", async () => {
    assert.doesNotMatch(readFileSync("dist/index.html", "utf8"), /nonce|unsafe-inline/);
    const page = await open();  // open() fails on any policy violation
    await page.click("#open-packs"); await page.waitForSelector("#packs .pack");
    assert.equal(await page.evaluate(() => getComputedStyle(document.documentElement).overflow), "hidden", "the page behind does not scroll");
    await page.keyboard.press("Escape"); await page.waitForSelector("#packs", { state: "detached" });
    assert.equal(await page.evaluate(() => getComputedStyle(document.documentElement).overflow), "visible");
    await page.click("#lang"); await page.waitForSelector("[role=menuitemradio]"); await page.keyboard.press("Escape");
    assert.equal(await page.locator("style").count(), 0);
    await page.context().close();
  });

  flow("closing a sheet returns focus to its opener", async () => {
    const page = await open();
    for (const id of ["open-packs", "open-about"]) for (const how of ["Escape", "Close", "swipe", "outside"]) {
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
    await page.click("#rec"); await label(page, "Record");
    const frames = () => page.evaluate(async () => { const n = window.frames; await new Promise(r => setTimeout(r, 1000)); return window.frames - n; });
    await page.setInputFiles("#file", { name: "l.wav", mimeType: "audio/wav", buffer: repeated(60) }); await mode(page, "file"); await page.waitForTimeout(600);
    const during = await frames(); assert.ok(during < 40, during + " frames in a second of file progress");  // only as it advances
    await page.click("#rec"); await label(page, "Record"); await page.waitForTimeout(2500);
    assert.ok(await frames() < 10, "idle");  // a loop makes 60; a toast leaving makes one or two
    // a download that is waiting: shown as progress, but nothing changes
    await page.click("#open-packs"); await page.click("#packs [data-act=main]"); await page.click("#packs [data-act=remove]"); await page.keyboard.press("Escape");
    await page.context().unrouteAll(); await page.context().route(packUrl, () => {});
    await page.click("#first-download"); await page.waitForSelector("text=Connecting"); await page.waitForTimeout(1500);
    assert.ok(await frames() < 10, "waiting download");
    await page.context().close();
  });

  flow("a finished recording without text can be cleared", async () => {
    const page = await open({ init: () => { navigator.mediaDevices.getUserMedia = async () => { const c = new AudioContext(), g = c.createGain(), o = c.createOscillator(), d = c.createMediaStreamDestination(); g.gain.value = 0.02; o.connect(g).connect(d); o.start(); return d.stream; }; } });
    await page.click("#rec"); await label(page, "Stop recording"); await page.waitForTimeout(1500);
    assert.ok(!await page.isVisible("#clear")); await page.click("#rec"); await label(page, "Record");
    await page.waitForSelector("text=No speech recognized");
    assert.ok(!await page.isVisible("#copy")); await page.click("#clear"); await page.waitForSelector("#empty");
    await page.context().close();
  });

  await Promise.all(flows);
});
